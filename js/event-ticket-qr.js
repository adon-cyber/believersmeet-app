(function () {
    'use strict';

    const MEMBER_TICKET = /^BM-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const GUEST_TICKET = /^BM-GUEST-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const FREE_COUPON = /^[A-Z0-9][A-Z0-9_-]{2,63}$/i;
    let scanner = null;
    let scannerStarting = false;
    let scannerStopping = false;

    function isAdmissionReference(value) {
        const reference = String(value || '').trim();
        return MEMBER_TICKET.test(reference)
            || GUEST_TICKET.test(reference)
            || FREE_COUPON.test(reference);
    }

    function renderTicketQrs(root) {
        if (!root || typeof root.querySelectorAll !== 'function') return false;
        const nodes = [];
        if (root.matches?.('[data-bm-ticket-qr]')) nodes.push(root);
        nodes.push(...root.querySelectorAll('[data-bm-ticket-qr]'));

        let allRendered = true;
        nodes.forEach(node => {
            if (node.dataset.bmTicketQrRendered === 'true') return;
            const reference = String(node.getAttribute('data-bm-ticket-qr') || '').trim();
            if (!isAdmissionReference(reference)) {
                node.textContent = 'QR unavailable. Check the admission reference with the organiser.';
                node.dataset.bmTicketQrRendered = 'true';
                allRendered = false;
                return;
            }

            if (!window.qrcanvas || typeof window.qrcanvas.qrcanvas !== 'function') {
                node.textContent = 'QR is loading. Please wait a moment before printing.';
                allRendered = false;
                return;
            }

            try {
                const canvas = window.qrcanvas.qrcanvas({
                    data: reference,
                    size: 220,
                    correctLevel: 'H'
                });
                if (!canvas || typeof canvas.getContext !== 'function') {
                    throw new Error('QR image could not be created.');
                }
                const context = canvas.getContext('2d', { willReadFrequently: true });
                if (!context || !canvas.width || !canvas.height) {
                    throw new Error('QR image could not be drawn.');
                }
                // A canvas width/height assignment clears its bitmap. Keep the
                // intrinsic dimensions created by QRCanvas; use CSS for sizing.
                const pixels = context.getImageData(0, 0, canvas.width, canvas.height).data;
                let darkModules = 0;
                for (let pixel = 0; pixel < pixels.length; pixel += 4) {
                    if (pixels[pixel + 3] > 0
                        && pixels[pixel] < 96
                        && pixels[pixel + 1] < 96
                        && pixels[pixel + 2] < 96) {
                        darkModules += 1;
                        if (darkModules >= 16) break;
                    }
                }
                if (darkModules < 16) {
                    throw new Error('QR image was created but contains no visible code modules.');
                }
                canvas.setAttribute('role', 'img');
                canvas.setAttribute('aria-label', 'Scannable event admission QR code');
                canvas.style.display = 'block';
                canvas.style.width = '160px';
                canvas.style.height = '160px';
                node.replaceChildren(canvas);
                node.dataset.bmTicketQrRendered = 'true';
            } catch (error) {
                console.warn('[events] ticket QR rendering failed:', error);
                node.textContent = 'QR could not be displayed. Please refresh the pass before printing.';
                allRendered = false;
            }
        });
        return allRendered;
    }

    function setScannerStatus(message, tone) {
        const status = document.getElementById('event-checkin-qr-status');
        if (!status) return;
        status.textContent = message;
        status.className = 'mt-2 rounded-lg px-3 py-2 text-xs ' + (
            tone === 'error'
                ? 'border border-rose-200 bg-rose-50 text-rose-800'
                : tone === 'success'
                    ? 'border border-emerald-200 bg-emerald-50 text-emerald-800'
                    : 'border border-blue-200 bg-blue-50 text-blue-900'
        );
        status.hidden = !message;
    }

    async function stopQrScanner(options) {
        const settings = options || {};
        if (scannerStopping) return;
        scannerStopping = true;
        const current = scanner;
        scanner = null;

        try {
            if (current && typeof current.stop === 'function') {
                try {
                    await current.stop();
                } catch (error) {
                    console.warn('[events] QR camera was already stopped:', error);
                }
                try {
                    await current.clear();
                } catch (error) {
                    console.warn('[events] QR camera preview cleanup was unavailable:', error);
                }
            }
        } finally {
            const reader = document.getElementById('event-checkin-qr-reader');
            const startButton = document.getElementById('event-checkin-qr-start');
            const stopButton = document.getElementById('event-checkin-qr-stop');
            if (reader) reader.classList.add('hidden');
            if (startButton) startButton.hidden = false;
            if (stopButton) stopButton.hidden = true;
            scannerStopping = false;
            if (!settings.preserveStatus && !settings.pageHidden) {
                setScannerStatus('Camera stopped. You can enter a ticket reference manually or scan another QR code.', 'info');
            }
        }
    }

    async function startQrScanner() {
        if (scanner || scannerStarting) return;
        const startButton = document.getElementById('event-checkin-qr-start');
        const stopButton = document.getElementById('event-checkin-qr-stop');
        const reader = document.getElementById('event-checkin-qr-reader');

        if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia) {
            setScannerStatus('Camera scanning needs a secure connection and a browser that supports camera access. Enter the ticket reference below instead.', 'error');
            return;
        }
        if (typeof window.Html5Qrcode !== 'function'
            || !window.Html5QrcodeSupportedFormats
            || typeof window.Html5QrcodeSupportedFormats.QR_CODE !== 'number') {
            setScannerStatus('The QR scanner is unavailable right now. Enter the ticket reference below instead.', 'error');
            return;
        }
        if (!reader) return;

        scannerStarting = true;
        if (startButton) {
            startButton.disabled = true;
            startButton.textContent = 'Opening camera…';
        }
        setScannerStatus('Allow camera access to scan the ticket QR code.', 'info');
        reader.classList.remove('hidden');

        try {
            let acceptedReference = false;
            const instance = new window.Html5Qrcode('event-checkin-qr-reader', {
                formatsToSupport: [window.Html5QrcodeSupportedFormats.QR_CODE],
                verbose: false
            });
            scanner = instance;

            await instance.start(
                { facingMode: 'environment' },
                { fps: 10, qrbox: { width: 220, height: 220 }, aspectRatio: 1 },
                async decodedText => {
                    const reference = String(decodedText || '').trim();
                    if (!isAdmissionReference(reference)) {
                        setScannerStatus('That QR code is not a recognised BelieversMeet admission pass. Keep scanning or enter the reference manually.', 'error');
                        return;
                    }
                    if (acceptedReference) return;
                    acceptedReference = true;

                    const input = document.getElementById('event-checkin-reference');
                    if (input) {
                        input.value = reference;
                        input.dispatchEvent(new Event('input', { bubbles: true }));
                    }
                    await stopQrScanner({ preserveStatus: true });
                    setScannerStatus('QR scanned. Review the reference, then select “Verify & Check In” to confirm admission.', 'success');
                },
                function () {
                    // Per-frame decode misses are expected while the camera is searching.
                }
            );

            if (!acceptedReference) {
                if (startButton) {
                    startButton.hidden = true;
                    startButton.disabled = false;
                    startButton.textContent = 'Scan QR ticket';
                }
                if (stopButton) stopButton.hidden = false;
                setScannerStatus('Point the camera at the QR code on the attendee’s ticket.', 'info');
            }
        } catch (error) {
            console.error('[events] QR camera could not start:', error);
            await stopQrScanner({ preserveStatus: true });
            setScannerStatus('The camera could not be opened. Check browser camera permission or enter the ticket reference manually.', 'error');
        } finally {
            scannerStarting = false;
            if (startButton && !startButton.hidden) {
                startButton.disabled = false;
                startButton.textContent = 'Scan QR ticket';
            }
        }
    }

    function initTicketQrTools() {
        renderTicketQrs(document);
        window.addEventListener('load', () => renderTicketQrs(document), { once: true });
        const observer = new MutationObserver(records => {
            records.forEach(record => {
                record.addedNodes.forEach(node => {
                    if (node.nodeType === 1) renderTicketQrs(node);
                });
            });
        });
        observer.observe(document.body, { childList: true, subtree: true });

        document.getElementById('event-checkin-qr-start')?.addEventListener('click', startQrScanner);
        document.getElementById('event-checkin-qr-stop')?.addEventListener('click', () => stopQrScanner());
        window.addEventListener('pagehide', () => stopQrScanner({ pageHidden: true, preserveStatus: true }));
    }

    window.BelieversMeetEventTicketQR = {
        render: renderTicketQrs,
        isAdmissionReference,
        startScanner: startQrScanner,
        stopScanner: stopQrScanner
    };

    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initTicketQrTools, { once: true });
    } else {
        initTicketQrTools();
    }
})();