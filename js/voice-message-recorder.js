(function () {
    'use strict';

    const BUCKET = 'chat-voice-messages';
    const MARKER = 'BMVOICE1:';
    const MAX_DURATION_SECONDS = 120;
    const MAX_FILE_BYTES = 8 * 1024 * 1024;
    const ALLOWED_MIME_TYPES = new Set(['audio/webm', 'audio/ogg', 'audio/mp4', 'audio/aac', 'audio/mpeg', 'audio/wav']);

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

    async function renderMessageContent(client, content) {
        const voice = parseVoiceContent(content);
        if (!String(content || '').startsWith(MARKER)) {
            return `<span class=\"bm-message-text\">${escapeHtml(content)}</span>`;
        }
        if (!voice) {
            return '<span class=\"bm-voice-unavailable\">This voice message cannot be displayed.</span>';
        }
        try {
            const { data, error } = await client.storage.from(BUCKET).createSignedUrl(voice.path, 3600);
            if (error) throw error;
            if (!data?.signedUrl) throw new Error('A playable link was not returned.');
            return `
                <div class=\"bm-voice-player\">
                    <div class=\"bm-voice-player-heading\"><i class=\"fas fa-microphone-lines\" aria-hidden=\"true\"></i><span>Voice message</span><span class=\"bm-voice-duration\">${voice.duration}s</span></div>
                    <audio controls preload=\"none\" controlslist=\"nodownload\" src=\"${escapeHtml(data.signedUrl)}\">Your browser does not support audio playback.</audio>
                </div>`;
        } catch (error) {
            console.warn('Voice message could not be opened:', error?.message || error);
            return '<span class=\"bm-voice-unavailable\"><i class=\"fas fa-lock mr-1\" aria-hidden=\"true\"></i>Voice message unavailable for this account.</span>';
        }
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
        const originalButtonHtml = button?.innerHTML || '<i class=\"fas fa-microphone\" aria-hidden=\"true\"></i>';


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
                button.disabled = busy || !canRecord();
                button.setAttribute('aria-pressed', String(recording));
                button.title = recording ? 'Stop recording' : 'Record a voice message';
                button.innerHTML = recording
                    ? '<i class=\"fas fa-stop\" aria-hidden=\"true\"></i><span class=\"sr-only\">Stop recording</span>'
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
            return `${String(minutes).padStart(2, '0')}:${String(remainder).padStart(2, '0')}`;
        }

        function stopRecording() {
            if (recorder && recorder.state === 'recording') recorder.stop();
        }

        async function startRecording() {
            if (busy || recorder?.state === 'recording') return;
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
                const contextChanged = captureContext && (
                    !latestContext ||
                    Object.keys(captureContext).some(key =>
                        String(latestContext[key] ?? '') !== String(captureContext[key] ?? '')
                    )
                );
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
                recorder.addEventListener('stop', async () => {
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
                    if (!blob.size || blob.size > MAX_FILE_BYTES) {
                        resetRecorder();
                        setStatus('Voice message is empty or exceeds the 8 MB limit.', 'error');
                        return;
                    }
                    busy = true;
                    setRecordingUi(false);
                    if (button) button.disabled = true;
                    setStatus('Sending voice message…', 'info');
                    try {
                        if (typeof onComplete !== 'function') throw new Error('Voice message sending is not configured.');
                        await onComplete(blob, audioMime, duration, captureContext);
                        setStatus('Voice message sent.', 'success');
                        resetRecorder();
                        setStatus('Voice message sent.', 'success');
                        window.setTimeout(() => setStatus('', 'info', false), 2200);
                    } catch (error) {
                        resetRecorder();
                        setStatus(error?.message || 'Voice message could not be sent.', 'error');
                    }
                }, { once: true });
                startedAt = Date.now();
                recorder.start(1000);
                setRecordingUi(true);
                setStatus(`Recording · 00:00 / ${formatDuration(maxDuration)} · Tap stop when ready.`, 'recording');
                timer = window.setInterval(() => {
                    const elapsed = Math.floor((Date.now() - startedAt) / 1000);
                    setStatus(`Recording · ${formatDuration(elapsed)} / ${formatDuration(maxDuration)} · Tap stop when ready.`, 'recording');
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
            },
            isRecording: () => recorder?.state === 'recording',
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
        createRecorder
    };
})();
