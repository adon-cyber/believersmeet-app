/* Shared church-first branding for authenticated workspace pages.
 * A linked church controls the workspace and public church profile identity.
 * Public homepage and public-church.html intentionally keep platform branding.
 */
(function () {
    'use strict';

    const DEFAULT_LOGO = 'images/BELIEVERS.LOGO.png';
    const LOGO_SELECTOR = 'img[data-bm-church-logo], img.bm-platform-logo, img.bm-site-footer__logo';
    let refreshPromise = null;

    function safeHttpUrl(value) {
        if (typeof value !== 'string' || !value.trim()) return null;
        try {
            const parsed = new URL(value, window.location.href);
            if (!['https:', 'http:'].includes(parsed.protocol)) return null;
            if (parsed.username || parsed.password) return null;
            return parsed.href;
        } catch (_) {
            return null;
        }
    }

    function initialsFor(name) {
        const words = String(name || 'Church').trim().split(/\s+/).filter(Boolean);
        return words.slice(0, 2).map(word => word.charAt(0).toUpperCase()).join('') || 'CH';
    }

    function getFallback(img) {
        const parent = img?.parentElement;
        if (!parent) return null;
        let fallback = parent.querySelector(':scope > .bm-church-logo-fallback');
        if (!fallback) {
            fallback = document.createElement('span');
            fallback.className = 'bm-church-logo-fallback';
            fallback.setAttribute('aria-hidden', 'true');
            img.insertAdjacentElement('afterend', fallback);
        }
        return fallback;
    }

    function setImages(url, churchName) {
        const linkedChurchName = String(churchName || '').trim();
        const candidate = safeHttpUrl(url);
        const hasChurchIdentity = Boolean(linkedChurchName);

        document.querySelectorAll(LOGO_SELECTOR).forEach(img => {
            const fallback = getFallback(img);

            if (!hasChurchIdentity) {
                img.style.display = '';
                img.classList.remove('bm-logo-image-failed');
                if (fallback) fallback.hidden = true;
                img.alt = 'BelieversMeet logo';
                img.src = DEFAULT_LOGO;
                img.onerror = function () {
                    this.classList.add('bm-logo-image-failed');
                };
                return;
            }

            if (!candidate) {
                img.removeAttribute('src');
                img.style.display = 'none';
                img.classList.add('bm-logo-image-failed');
                img.alt = '';
                if (fallback) {
                    fallback.textContent = initialsFor(linkedChurchName);
                    fallback.hidden = false;
                }
                return;
            }

            img.style.display = '';
            img.classList.remove('bm-logo-image-failed');
            img.dataset.bmOriginalSrc = candidate;
            if (fallback) fallback.hidden = true;
            img.alt = `${linkedChurchName} logo`;
            img.onload = function () {
                this.classList.remove('bm-logo-image-failed');
                if (fallback) fallback.hidden = true;
            };
            img.onerror = function () {
                this.style.display = 'none';
                this.classList.add('bm-logo-image-failed');
                if (fallback) {
                    fallback.textContent = initialsFor(linkedChurchName);
                    fallback.hidden = false;
                }
            };
            img.src = candidate;
        });

        document.querySelectorAll('[data-bm-church-name], .bm-site-footer__brand-name').forEach(node => {
            node.textContent = hasChurchIdentity ? linkedChurchName : 'BelieversMeet';
            node.setAttribute('aria-label', hasChurchIdentity ? linkedChurchName : 'BelieversMeet');
        });
    }

    async function refresh(explicitChurchId) {
        if (refreshPromise) return refreshPromise;
        refreshPromise = (async () => {
            if (!document.querySelector(LOGO_SELECTOR)) return;

            setImages(null, null);
            const client = window.sbClient || window.supabaseClient;
            if (!client?.auth) return;

            let churchId = explicitChurchId || null;
            if (!churchId) {
                const { data: authData, error: authError } = await client.auth.getUser();
                if (authError || !authData?.user) return;
                const { data: profile, error: profileError } = await client
                    .from('profiles')
                    .select('church_id')
                    .eq('id', authData.user.id)
                    .maybeSingle();
                if (profileError || !profile?.church_id) return;
                churchId = profile.church_id;
            }

            const { data: church, error } = await client
                .from('churches')
                .select('name, logo_url')
                .eq('id', churchId)
                .maybeSingle();
            if (error || !church) return;

            // A linked church without an uploaded logo gets its own initials,
            // never the BelieversMeet logo as a false church identity.
            setImages(church.logo_url, church.name || 'Church');
        })().catch(error => {
            console.warn('Church branding could not be loaded; using the platform fallback.', error);
        }).finally(() => {
            refreshPromise = null;
        });
        return refreshPromise;
    }

    window.BelieversMeetChurchBranding = { refresh, setImages };
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', () => void refresh(), { once: true });
    } else {
        void refresh();
    }
})();
