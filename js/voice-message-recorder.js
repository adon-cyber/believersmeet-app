(function () {
    'use strict';

    const BUCKET = 'chat-voice-messages';
    const MARKER = 'BMVOICE1:';
    const MAX_DURATION_SECONDS = 120;
    const MAX_FILE_BYTES = 8 * 1024 * 1024;
    const ALLOWED_MIME_TYPES = new Set(['audio/webm', 'audio/ogg', 'audio/mp4', 'audio/aac', 'audio/mpeg', 'audio/wav']);
    const ATTACHMENT_BUCKET = 'chat-attachments';
    const ATTACHMENT_MARKER = 'BMATTACH1:';
    const MAX_ATTACHMENT_BYTES = 15 * 1024 * 1024;
    const ATTACHMENT_MIME_EXTENSIONS = Object.freeze({
        'application/pdf': 'pdf',
        'image/jpeg': 'jpg',
        'image/png': 'png',
        'image/webp': 'webp',
        'image/gif': 'gif',
        'text/plain': 'txt',
        'text/csv': 'csv',
        'application/msword': 'doc',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'docx',
        'application/vnd.ms-excel': 'xls',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'xlsx',
        'application/vnd.ms-powerpoint': 'ppt',
        'application/vnd.openxmlformats-officedocument.presentationml.presentation': 'pptx',
        'application/zip': 'zip'
    });
    const ALLOWED_ATTACHMENT_MIME_TYPES = new Set(Object.keys(ATTACHMENT_MIME_EXTENSIONS));

    function escapeHtml(value) {
        return String(value ?? '').replace(/[&<>\"']/g, character => ({
            '&': '&amp;', '<': '&lt;', '>': '&gt;', '\"': '&quot;', "'": '&#39;'
        })[character]);
    }

    function baseMimeType(value) {
        const mime = String(value || '').split(';')[0].trim().toLowerCase();
        return ALLOWED_MIME_TYPES.has(mime) ? mime : '';
    }

    function extensionForMime(value) {
        const type = baseMimeType(value);
        return ({
            'audio/webm': 'webm',
            'audio/ogg': 'ogg',
            'audio/mp4': 'm4a',
            'audio/aac': 'aac',
            'audio/mpeg': 'mp3',
            'audio/wav': 'wav'
        })[type] || 'webm';
    }

    function chooseRecorderMime() {
        if (typeof MediaRecorder === 'undefined') return '';
        const options = ['audio/webm;codecs=opus', 'audio/ogg;codecs=opus', 'audio/mp4'];
        return options.find(type => {
            try { return MediaRecorder.isTypeSupported(type); } catch (_) { return false; }
        }) || '';
    }

    function createVoiceContent(path, duration, mime) {
        const normalizedMime = baseMimeType(mime);
        if (!normalizedMime) throw new Error('This browser audio format is not supported.');
        return MARKER + JSON.stringify({
            version: 1,
            path: String(path),
            duration: Math.max(1, Math.min(MAX_DURATION_SECONDS, Math.round(Number(duration) || 1))),
            mime: normalizedMime
        });
    }

    function parseVoiceContent(content) {
        if (typeof content !== 'string' || !content.startsWith(MARKER)) return null;
        try {
            const payload = JSON.parse(content.slice(MARKER.length));
            const path = String(payload.path || '');
            const duration = Number(payload.duration);
            const mime = baseMimeType(payload.mime);
            const segments = path.split('/');
            const validRoot = segments[0] === 'direct' || segments[0] === 'groups';
            const validUuid = value => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value || '');
            const validPath = validRoot && !path.includes('..') &&
                (segments[0] === 'direct'
                    ? segments.length === 5 && validUuid(segments[1]) && validUuid(segments[2]) && ['general', 'finance'].includes(segments[3])
                    : segments.length === 4 && validUuid(segments[1]) && validUuid(segments[2]));
            if (payload.version !== 1 || !validPath || !mime || !Number.isFinite(duration) || duration < 1 || duration > MAX_DURATION_SECONDS) return null;
            return { path, duration: Math.round(duration), mime };
        } catch (_) {
            return null;
        }
    }

    function isValidChatStoragePath(path) {
        const value = String(path || '');
        const segments = value.split('/');
        const validUuid = part => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(part || '');
        if (value.includes('..') || segments.some(part => !part)) return false;
        if (segments[0] === 'direct') {
            return segments.length === 5
                && validUuid(segments[1])
                && validUuid(segments[2])
                && ['general', 'finance'].includes(segments[3])
                && /^[A-Za-z0-9._-]{1,100}$/.test(segments[4]);
        }
        if (segments[0] === 'groups') {
            return segments.length === 4
                && validUuid(segments[1])
                && validUuid(segments[2])
                && /^[A-Za-z0-9._-]{1,100}$/.test(segments[3]);
        }
        return false;
    }

    function getAttachmentMimeType(file) {
        return String(file?.type || '').split(';')[0].trim().toLowerCase();
    }

    function extensionForAttachment(file) {
        const mime = getAttachmentMimeType(file);
        return ALLOWED_ATTACHMENT_MIME_TYPES.has(mime) ? ATTACHMENT_MIME_EXTENSIONS[mime] : '';
    }

    function formatFileSize(bytes) {
        const value = Number(bytes) || 0;
        if (value < 1024) return `${value} B`;
        if (value < 1024 * 1024) return `${(value / 1024).toFixed(0)} KB`;
        return `${(value / (1024 * 1024)).toFixed(1)} MB`;
    }

    function createAttachmentContent(path, filename, size, mime) {
        const safePath = String(path || '');
        const safeName = String(filename || '').trim();
        const fileSize = Number(size);
        const contentType = String(mime || '').split(';')[0].trim().toLowerCase();
        if (!isValidChatStoragePath(safePath)) throw new Error('The attachment storage path is invalid.');
        if (!safeName || safeName.length > 240 || /[\/\\\x00-\x1f]/.test(safeName)) {
            throw new Error('The attachment filename is invalid.');
        }
        if (!Number.isSafeInteger(fileSize) || fileSize < 1 || fileSize > MAX_ATTACHMENT_BYTES) {
            throw new Error('Attachments must be smaller than 15 MB.');
        }
        if (!ALLOWED_ATTACHMENT_MIME_TYPES.has(contentType)) {
            throw new Error('This file type is not supported in chat.');
        }
        return ATTACHMENT_MARKER + JSON.stringify({
            version: 1,
            path: safePath,
            filename: safeName,
            size: fileSize,
            mime: contentType
        });
    }

    function parseAttachmentContent(content) {
        if (typeof content !== 'string' || !content.startsWith(ATTACHMENT_MARKER)) return null;
        try {
            const payload = JSON.parse(content.slice(ATTACHMENT_MARKER.length));
            const path = String(payload.path || '');
            const filename = String(payload.filename || '');
            const size = Number(payload.size);
            const mime = String(payload.mime || '').split(';')[0].trim().toLowerCase();
            if (payload.version !== 1
                || !isValidChatStoragePath(path)
                || !filename
                || filename.length > 240
                || /[\/\\\x00-\x1f]/.test(filename)
                || !Number.isSafeInteger(size)
                || size < 1
                || size > MAX_ATTACHMENT_BYTES
                || !ALLOWED_ATTACHMENT_MIME_TYPES.has(mime)) return null;
            return { path, filename, size, mime };
        } catch (_) {
            return null;
        }
    }

    async function renderMessageContent(client, content) {
        const value = String(content ?? '');
        const voice = parseVoiceContent(value);
        if (value.startsWith(MARKER)) {
            if (!voice) return '<span class="bm-voice-unavailable">This voice message cannot be displayed.</span>';
            try {
                const { data, error } = await client.storage.from(BUCKET).createSignedUrl(voice.path, 3600);
                if (error) throw error;
                if (!data?.signedUrl) throw new Error('A playable link was not returned.');
                return `
                    <div class="bm-voice-player">
                        <div class="bm-voice-player-heading"><i class="fas fa-microphone-lines" aria-hidden="true"></i><span>Voice message</span><span class="bm-voice-duration">${voice.duration}s</span></div>
                        <audio controls preload="none" controlslist="nodownload" src="${escapeHtml(data.signedUrl)}">Your browser does not support audio playback.</audio>
                    </div>`;
            } catch (error) {
                console.warn('Voice message could not be opened:', error?.message || error);
                return '<span class="bm-voice-unavailable"><i class="fas fa-lock mr-1" aria-hidden="true"></i>Voice message unavailable for this account.</span>';
            }
        }

        const attachment = parseAttachmentContent(value);
        if (value.startsWith(ATTACHMENT_MARKER)) {
            if (!attachment) return '<span class="bm-attachment-unavailable">This attachment cannot be displayed.</span>';
            try {
                const { data, error } = await client.storage.from(ATTACHMENT_BUCKET).createSignedUrl(attachment.path, 3600);
                if (error) throw error;
                if (!data?.signedUrl) throw new Error('A secure file link was not returned.');
                const url = escapeHtml(data.signedUrl);
                const filename = escapeHtml(attachment.filename);
                const fileSize = formatFileSize(attachment.size);
                const imagePreview = attachment.mime.startsWith('image/')
                    ? `<a class="bm-chat-attachment-preview" href="${url}" target="_blank" rel="noopener noreferrer" aria-label="Open ${filename}">
                           <img src="${url}" alt="${filename}" loading="lazy">
                       </a>`
                    : '';
                const icon = attachment.mime.startsWith('image/') ? 'fa-image'
                    : attachment.mime === 'application/pdf' ? 'fa-file-pdf'
                    : attachment.mime.includes('word') || attachment.mime === 'application/msword' ? 'fa-file-word'
                    : attachment.mime.includes('spreadsheet') || attachment.mime.includes('excel') || attachment.mime === 'text/csv' ? 'fa-file-excel'
                    : attachment.mime.includes('presentation') || attachment.mime.includes('powerpoint') ? 'fa-file-powerpoint'
                    : attachment.mime === 'application/zip' ? 'fa-file-zipper'
                    : 'fa-file-lines';
                return `
                    <div class="bm-chat-attachment">
                        ${imagePreview}
                        <a class="bm-chat-attachment-file" href="${url}" target="_blank" rel="noopener noreferrer" download="${filename}">
                            <span class="bm-chat-attachment-icon"><i class="fas ${icon}" aria-hidden="true"></i></span>
                            <span class="bm-chat-attachment-details">
                                <strong>${filename}</strong>
                                <small>${fileSize}</small>
                            </span>
                            <i class="fas fa-download bm-chat-attachment-download" aria-hidden="true"></i>
                        </a>
                    </div>`;
            } catch (error) {
                console.warn('Chat attachment could not be opened:', error?.message || error);
                return '<span class="bm-attachment-unavailable"><i class="fas fa-lock mr-1" aria-hidden="true"></i>Attachment unavailable for this account.</span>';
            }
        }

        return `<span class="bm-message-text">${escapeHtml(value).replace(/\r?\n/g, '<br>')}</span>`;
    }

    async function uploadAttachment(client, path, file) {
        if (!client?.storage || !file) throw new Error('Choose a file to attach.');
        if (!isValidChatStoragePath(path)) throw new Error('The attachment storage path is invalid.');
        if (file.size < 1 || file.size > MAX_ATTACHMENT_BYTES) throw new Error('Choose a file smaller than 15 MB.');
        const contentType = getAttachmentMimeType(file);
        if (!ALLOWED_ATTACHMENT_MIME_TYPES.has(contentType)) {
            throw new Error('Choose a PDF, image, Office document, CSV, text or ZIP file.');
        }
        const { error } = await client.storage.from(ATTACHMENT_BUCKET).upload(path, file, {
            contentType,
            cacheControl: '3600',
            upsert: false
        });
        if (error) throw error;
        return { path, filename: String(file.name || 'Attachment').slice(0, 240), size: file.size, mime: contentType };
    }

    async function removeAttachment(client, path) {
        if (!client?.storage || !path) return;
        const { error } = await client.storage.from(ATTACHMENT_BUCKET).remove([path]);
        if (error) console.warn('An unsent chat attachment could not be removed:', error.message);
    }
    async function upload(client, path, blob, mime) {
        if (!client?.storage || !(blob instanceof Blob)) throw new Error('Voice message upload is not available.');
        if (blob.size < 1 || blob.size > MAX_FILE_BYTES) throw new Error('Voice messages must be smaller than 8 MB.');
        const contentType = baseMimeType(mime || blob.type);
        if (!ALLOWED_MIME_TYPES.has(contentType)) throw new Error('This browser audio format is not supported.');
        const { error } = await client.storage.from(BUCKET).upload(path, blob, {
            contentType,
            cacheControl: '3600',
            upsert: false
        });
        if (error) throw error;
        return { path, mime: contentType };
    }

    async function remove(client, path) {
        if (!client?.storage || !path) return;
        const { error } = await client.storage.from(BUCKET).remove([path]);
        if (error) console.warn('An unsent voice recording could not be removed:', error.message);
    }

    function createRecorder(options) {
        const button = options?.button;
        const status = options?.status;
        const cancelButton = options?.cancelButton;
        const previewElement = options?.previewElement;
        const onComplete = options?.onComplete;
        const getContext = options?.getContext;
        const canRecord = typeof options?.canRecord === 'function' ? options.canRecord : () => true;
        const maxDuration = Math.max(10, Math.min(MAX_DURATION_SECONDS, Number(options?.maxDuration) || MAX_DURATION_SECONDS));
        let recorder = null;
        let stream = null;
        let chunks = [];
        let timer = null;
        let startedAt = 0;
        let cancelled = false;
        let busy = false;
        let captureContext = null;
        let pendingRecording = null;
        let previewUrl = '';
        const originalButtonHtml = button?.innerHTML || '<i class="fas fa-microphone" aria-hidden="true"></i>';

        function setStatus(message, kind = 'info', visible = true) {
            if (!status) return;
            status.textContent = message || '';
            status.dataset.state = kind;
            status.classList.toggle('hidden', !visible || !message);
        }

        function stopTracks() {
            if (stream) stream.getTracks().forEach(track => track.stop());
            stream = null;
        }

        function setRecordingUi(recording) {
            if (button) {
                button.disabled = busy || Boolean(pendingRecording) || !canRecord();
                button.setAttribute('aria-pressed', String(recording));
                button.title = recording ? 'Stop recording' : 'Record a voice message';
                button.innerHTML = recording
                    ? '<i class="fas fa-stop" aria-hidden="true"></i><span class="sr-only">Stop recording</span>'
                    : originalButtonHtml;
                button.classList.toggle('is-recording', recording);
            }
            if (cancelButton) {
                cancelButton.disabled = busy;
                cancelButton.classList.toggle('hidden', !recording || busy);
            }
        }

        function resetRecorder() {
            if (timer) window.clearInterval(timer);
            timer = null;
            stopTracks();
            recorder = null;
            chunks = [];
            captureContext = null;
            cancelled = false;
            busy = false;
            setRecordingUi(false);
        }

        function formatDuration(seconds) {
            const minutes = Math.floor(seconds / 60);
            const remainder = seconds % 60;
            return String(minutes).padStart(2, '0') + ':' + String(remainder).padStart(2, '0');
        }

        function stopRecording() {
            if (recorder && recorder.state === 'recording') recorder.stop();
        }

        function clearPreview() {
            if (previewUrl) URL.revokeObjectURL(previewUrl);
            previewUrl = '';
            pendingRecording = null;
            if (previewElement) {
                previewElement.replaceChildren();
                previewElement.classList.add('hidden');
            }
            setRecordingUi(false);
        }

        function contextsMatch(saved, current) {
            if (!saved || !current) return false;
            return Object.keys(saved).every(key =>
                String(saved[key] ?? '') === String(current[key] ?? '')
            );
        }

        async function sendPreview() {
            if (!pendingRecording || busy) return;
            const recording = pendingRecording;
            if (typeof getContext === 'function') {
                const latestContext = getContext();
                if (!contextsMatch(recording.context, latestContext)) {
                    clearPreview();
                    setStatus('The selected conversation changed. Your voice preview was discarded; please record it again in the correct chat.', 'error');
                    return;
                }
            }

            busy = true;
            setRecordingUi(false);
            if (button) button.disabled = true;
            const sendButton = previewElement?.querySelector('[data-voice-preview-send]');
            const discardButton = previewElement?.querySelector('[data-voice-preview-discard]');
            if (sendButton) {
                sendButton.disabled = true;
                sendButton.textContent = 'Sending…';
            }
            if (discardButton) discardButton.disabled = true;
            setStatus('Sending voice message…', 'info');

            try {
                if (typeof onComplete !== 'function') throw new Error('Voice message sending is not configured.');
                await onComplete(recording.blob, recording.mime, recording.duration, recording.context);
                busy = false;
                clearPreview();
                setStatus('Your voice message has been sent.', 'success');
                window.setTimeout(() => setStatus('', 'info', false), 2200);
            } catch (error) {
                busy = false;
                setRecordingUi(false);
                if (sendButton) {
                    sendButton.disabled = false;
                    sendButton.textContent = 'Send voice message';
                }
                if (discardButton) discardButton.disabled = false;
                setStatus(error?.message || 'Voice message could not be sent. You can retry or discard the preview.', 'error');
            }
        }

        function showPreview(blob, mime, duration, context) {
            pendingRecording = { blob, mime, duration, context };
            if (!previewElement) {
                void sendPreview();
                return;
            }

            previewUrl = URL.createObjectURL(blob);
            const card = document.createElement('div');
            card.className = 'bm-voice-preview-card rounded-xl border border-blue-200 bg-blue-50 p-3';

            const heading = document.createElement('div');
            heading.className = 'mb-2 flex flex-wrap items-center justify-between gap-2';
            const title = document.createElement('span');
            title.className = 'text-xs font-extrabold text-blue-950';
            title.textContent = 'Listen before sending';
            const length = document.createElement('span');
            length.className = 'text-[11px] font-semibold text-blue-800';
            length.textContent = formatDuration(duration);
            heading.append(title, length);

            const audio = document.createElement('audio');
            audio.controls = true;
            audio.preload = 'metadata';
            audio.src = previewUrl;
            audio.className = 'w-full';
            audio.setAttribute('aria-label', 'Preview your recorded voice message');

            const actions = document.createElement('div');
            actions.className = 'mt-3 flex flex-wrap justify-end gap-2';

            const discard = document.createElement('button');
            discard.type = 'button';
            discard.dataset.voicePreviewDiscard = 'true';
            discard.className = 'rounded-lg border border-slate-300 bg-white px-3 py-2 text-xs font-bold text-slate-700 hover:bg-slate-100';
            discard.textContent = 'Discard';
            discard.addEventListener('click', () => {
                clearPreview();
                setStatus('Voice preview discarded.', 'info');
                window.setTimeout(() => setStatus('', 'info', false), 1600);
            });

            const send = document.createElement('button');
            send.type = 'button';
            send.dataset.voicePreviewSend = 'true';
            send.className = 'rounded-lg bg-blue-700 px-4 py-2 text-xs font-bold text-white hover:bg-blue-800';
            send.textContent = 'Send voice message';
            send.addEventListener('click', () => { void sendPreview(); });

            actions.append(discard, send);
            card.append(heading, audio, actions);
            previewElement.replaceChildren(card);
            previewElement.classList.remove('hidden');
            setRecordingUi(false);
            setStatus('Your recording is ready. Listen before sending it, or discard it and record again.', 'success');
        }

        async function startRecording() {
            if (busy || pendingRecording || recorder?.state === 'recording') return;
            if (!canRecord()) {
                setStatus('Select an available conversation before recording a voice message.', 'info');
                return;
            }
            if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === 'undefined') {
                setStatus('Voice recording requires a supported browser on a secure HTTPS connection.', 'error');
                return;
            }
            if (!button) return;
            button.disabled = true;
            setStatus('Requesting microphone access…', 'info');
            try {
                captureContext = typeof getContext === 'function' ? getContext() : null;
                stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true } });
                const latestContext = typeof getContext === 'function' ? getContext() : null;
                const contextChanged = captureContext && !contextsMatch(captureContext, latestContext);
                if (!canRecord() || contextChanged) {
                    resetRecorder();
                    setStatus('The selected conversation changed before recording started. Please try again.', 'info');
                    return;
                }
                const mime = chooseRecorderMime();
                recorder = mime
                    ? new MediaRecorder(stream, { mimeType: mime, audioBitsPerSecond: 64000 })
                    : new MediaRecorder(stream, { audioBitsPerSecond: 64000 });
                chunks = [];
                cancelled = false;
                recorder.addEventListener('dataavailable', event => {
                    if (event.data && event.data.size) chunks.push(event.data);
                });
                recorder.addEventListener('error', event => {
                    console.error('Voice recorder error:', event.error || event);
                    setStatus('Recording failed. Please try again.', 'error');
                    resetRecorder();
                }, { once: true });
                recorder.addEventListener('stop', () => {
                    if (timer) window.clearInterval(timer);
                    timer = null;
                    stopTracks();
                    if (cancelled) {
                        resetRecorder();
                        setStatus('Recording discarded.', 'info', true);
                        window.setTimeout(() => setStatus('', 'info', false), 1800);
                        return;
                    }
                    const duration = Math.max(1, Math.min(maxDuration, Math.round((Date.now() - startedAt) / 1000)));
                    const blob = new Blob(chunks, { type: recorder?.mimeType || mime || 'audio/webm' });
                    const audioMime = baseMimeType(blob.type);
                    const savedContext = captureContext ? { ...captureContext } : null;
                    if (!blob.size || blob.size > MAX_FILE_BYTES) {
                        resetRecorder();
                        setStatus('Voice message is empty or exceeds the 8 MB limit.', 'error');
                        return;
                    }
                    resetRecorder();
                    showPreview(blob, audioMime, duration, savedContext);
                }, { once: true });
                startedAt = Date.now();
                recorder.start(1000);
                setRecordingUi(true);
                setStatus('Recording · 00:00 / ' + formatDuration(maxDuration) + ' · Tap stop when ready.', 'recording');
                timer = window.setInterval(() => {
                    const elapsed = Math.floor((Date.now() - startedAt) / 1000);
                    setStatus('Recording · ' + formatDuration(elapsed) + ' / ' + formatDuration(maxDuration) + ' · Tap stop when ready.', 'recording');
                    if (elapsed >= maxDuration) stopRecording();
                }, 1000);
            } catch (error) {
                resetRecorder();
                const message = error?.name === 'NotAllowedError' || error?.name === 'SecurityError'
                    ? 'Microphone access was denied. Allow microphone access in your browser and try again.'
                    : error?.name === 'NotFoundError'
                        ? 'No microphone was found on this device.'
                        : error?.message || 'Could not start voice recording.';
                setStatus(message, 'error');
            }
        }

        button?.addEventListener('click', () => {
            if (recorder?.state === 'recording') stopRecording();
            else void startRecording();
        });
        cancelButton?.addEventListener('click', () => {
            if (!recorder || recorder.state !== 'recording') return;
            cancelled = true;
            stopRecording();
        });

        return {
            start: startRecording,
            stop: stopRecording,
            cancel: () => {
                if (recorder?.state === 'recording') { cancelled = true; stopRecording(); }
                clearPreview();
            },
            discardPreview: clearPreview,
            isRecording: () => recorder?.state === 'recording',
            isPreviewPending: () => Boolean(pendingRecording),
            refresh: () => setRecordingUi(recorder?.state === 'recording')
        };
    }

    window.BelieversMeetVoiceMessages = {
        bucket: BUCKET,
        marker: MARKER,
        maxDurationSeconds: MAX_DURATION_SECONDS,
        maxFileBytes: MAX_FILE_BYTES,
        baseMimeType,
        extensionForMime,
        createVoiceContent,
        parseVoiceContent,
        renderMessageContent,
        upload,
        remove,
        createRecorder,
        attachmentBucket: ATTACHMENT_BUCKET,
        attachmentMarker: ATTACHMENT_MARKER,
        maxAttachmentBytes: MAX_ATTACHMENT_BYTES,
        allowedAttachmentMimeTypes: [...ALLOWED_ATTACHMENT_MIME_TYPES],
        extensionForAttachment,
        createAttachmentContent,
        parseAttachmentContent,
        uploadAttachment,
        removeAttachment,
        formatFileSize
    };

    // Shared name for message renderers; keep the original voice alias for
    // existing pages while attachment support is added to the same pipeline.
    window.BelieversMeetChatMedia = window.BelieversMeetVoiceMessages;
})();
