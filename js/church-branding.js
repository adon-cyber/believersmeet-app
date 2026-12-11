/* BelieversMeet authenticated church branding.
 * Public pages that intentionally represent BelieversMeet itself should not load this file.
 * The church relationship comes from the authenticated profile, never localStorage.
 */
(function () {
    'use strict';

    const DEFAULT_LOGO = 'images/BELIEVERS.LOGO.png';
    const MAX_LOGO_BYTES = 2 * 1024 * 1024;
    const ALLOWED_LOGO_TYPES = new Set(['image/jpeg', 'image/png', 'image/webp']);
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

    function logoTargets() {
        return document.querySelectorAll(
            'img[data-bm-church-logo], img.bm-platform-logo, img.bm-site-footer__logo'
        );
    }

    function setFallbackVisible(img, visible) {
        const fallback = img?.parentElement?.querySelector('.bm-workspace-logo-fallback');
        if (fallback) fallback.classList.toggle('is-visible', !!visible);
    }

    function setImages(url, churchName) {
        const logoUrl = safeHttpUrl(url);
        const candidate = logoUrl || DEFAULT_LOGO;

        logoTargets().forEach((img) => {
            img.classList.remove('bm-logo-image-failed');
            img.classList.toggle('bm-church-logo-active', !!logoUrl);
            img.dataset.bmOriginalSrc = candidate;
            img.dataset.bmFallbackAttempted = 'false';
            setFallbackVisible(img, false);

            img.onload = function () {
                this.classList.remove('bm-logo-image-failed');
                setFallbackVisible(this, false);
            };
            img.onerror = function () {
                if (this.dataset.bmFallbackAttempted !== 'true' && this.dataset.bmOriginalSrc !== DEFAULT_LOGO) {
                    this.dataset.bmFallbackAttempted = 'true';
                    this.alt = 'BelieversMeet logo';
                    this.src = DEFAULT_LOGO;
                    return;
                }
                this.classList.add('bm-logo-image-failed');
                this.alt = '';
                setFallbackVisible(this, true);
            };

            img.alt = logoUrl && churchName ? `${churchName} logo` : 'BelieversMeet logo';
            img.src = candidate;
        });

        if (churchName) {
            document.querySelectorAll('[data-bm-church-name], .bm-workspace-brand-label, .bm-site-footer__brand-name')
                .forEach((node) => {
                    node.textContent = churchName;
                });
            document.querySelectorAll('[data-bm-church-identity]').forEach((node) => {
                node.setAttribute('aria-label', churchName);
                node.setAttribute('title', churchName);
            });
        }
    }

    function resetBranding() {
        setImages(DEFAULT_LOGO, null);
        document.querySelectorAll('.bm-workspace-brand-label, .bm-site-footer__brand-name')
            .forEach((node) => { node.textContent = 'BelieversMeet'; });
    }

    async function refresh(explicitChurchId) {
        if (refreshPromise) return refreshPromise;

        refreshPromise = (async () => {
            const hasLogoTargets = logoTargets().length > 0;
            const hasBrandNameTargets = document.querySelectorAll(
                '[data-bm-church-name], .bm-workspace-brand-label, .bm-site-footer__brand-name'
            ).length > 0;
            if (!hasLogoTargets && !hasBrandNameTargets) return;

            resetBranding();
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
            setImages(church.logo_url, church.name || null);
        })().catch((error) => {
            console.warn('Church branding could not be loaded; using BelieversMeet fallback.', error);
        }).finally(() => {
            refreshPromise = null;
        });

        return refreshPromise;
    }

    async function uploadLogo(file, explicitChurchId) {
        const client = window.sbClient || window.supabaseClient;
        if (!client?.auth) throw new Error('The church branding service is unavailable. Refresh and try again.');

        if (!(file instanceof File) || !ALLOWED_LOGO_TYPES.has(file.type)) {
            throw new Error('Choose a JPG, PNG or WebP church logo.');
        }
        if (file.size <= 0 || file.size > MAX_LOGO_BYTES) {
            throw new Error('The church logo must be no larger than 2 MB.');
        }

        const { data: authData, error: authError } = await client.auth.getUser();
        if (authError || !authData?.user) throw new Error('Sign in again before updating the church logo.');

        let churchId = explicitChurchId || null;
        if (!churchId) {
            const { data: profile, error: profileError } = await client
                .from('profiles')
                .select('church_id')
                .eq('id', authData.user.id)
                .maybeSingle();
            if (profileError) throw profileError;
            churchId = profile?.church_id || null;
        }
        if (!churchId) throw new Error('This account is not linked to a church.');

        const extension = file.type === 'image/jpeg' ? 'jpg' : file.type === 'image/png' ? 'png' : 'webp';
        const objectPath = `${authData.user.id}/church-branding/${churchId}-${crypto.randomUUID()}.${extension}`;
        const bucket = client.storage.from('avatars');
        const { error: uploadError } = await bucket.upload(objectPath, file, {
            upsert: false,
            contentType: file.type,
            cacheControl: '3600'
        });
        if (uploadError) throw uploadError;

        const { data: publicUrlData } = bucket.getPublicUrl(objectPath);
        const logoUrl = safeHttpUrl(publicUrlData?.publicUrl);
        if (!logoUrl) {
            await bucket.remove([objectPath]).catch(() => {});
            throw new Error('The church logo uploaded, but its public URL could not be verified.');
        }

        const { error: updateError } = await client.rpc('update_church_branding', {
            p_church_id: churchId,
            p_logo_url: logoUrl
        });
        if (updateError) {
            await bucket.remove([objectPath]).catch(() => {});
            throw updateError;
        }

        await refresh(churchId);
        return logoUrl;
    }

    window.BelieversMeetChurchBranding = { refresh, setImages, uploadLogo };
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', () => void refresh(), { once: true });
    } else {
        void refresh();
    }
})();