/* BelieversMeet persistent light/dark theme controller. */
(function () {
    'use strict';

    const STORAGE_KEY = 'bm-theme';
    const LINK_ID = 'bm-theme-mode-css';
    let activeTheme = 'light';

    function readPreference() {
        try {
            const value = window.localStorage.getItem(STORAGE_KEY);
            return ['light', 'dark', 'system'].includes(value) ? value : 'system';
        } catch (_) {
            return 'system';
        }
    }

    function resolveTheme(preference) {
        if (preference === 'light' || preference === 'dark') return preference;
        return window.matchMedia?.('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
    }

    function ensureStylesheet() {
        if (document.getElementById(LINK_ID)) return;
        const link = document.createElement('link');
        link.id = LINK_ID;
        link.rel = 'stylesheet';
        link.href = 'css/theme-mode.css?v=20261222-theme-v1';
        document.head.appendChild(link);
    }

    function updateButton(button) {
        const isDark = activeTheme === 'dark';
        const icon = button.querySelector('[data-bm-theme-icon]');
        if (icon) icon.className = 'fas ' + (isDark ? 'fa-sun' : 'fa-moon');
        const label = isDark ? 'Switch to light mode' : 'Switch to dark mode';
        button.setAttribute('aria-label', label);
        button.setAttribute('title', label);
        button.setAttribute('aria-pressed', String(isDark));
        const hiddenText = button.querySelector('[data-bm-theme-label]');
        if (hiddenText) hiddenText.textContent = label;
    }

    function apply(theme) {
        activeTheme = theme === 'dark' ? 'dark' : 'light';
        document.documentElement.dataset.bmTheme = activeTheme;
        document.documentElement.classList.toggle('dark', activeTheme === 'dark');
        document.querySelectorAll('[data-bm-theme-toggle]').forEach(updateButton);
    }

    function toggle() {
        const next = activeTheme === 'dark' ? 'light' : 'dark';
        try { window.localStorage.setItem(STORAGE_KEY, next); } catch (_) {}
        apply(next);
        return next;
    }

    function mount(root = document) {
        ensureStylesheet();
        const buttons = root.querySelectorAll ? root.querySelectorAll('[data-bm-theme-toggle]') : [];
        buttons.forEach(button => {
            if (button.dataset.bmThemeBound !== 'true') {
                button.dataset.bmThemeBound = 'true';
                button.addEventListener('click', toggle);
            }
            updateButton(button);
        });
    }

    function initialize() {
        ensureStylesheet();
        apply(resolveTheme(readPreference()));
        const media = window.matchMedia?.('(prefers-color-scheme: dark)');
        media?.addEventListener?.('change', () => {
            if (readPreference() === 'system') apply(resolveTheme('system'));
        });
    }

    window.BelieversMeetTheme = Object.freeze({
        mount,
        toggle,
        getTheme: () => activeTheme,
        getPreference: readPreference
    });

    initialize();
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', () => mount(document), { once: true });
    } else {
        mount(document);
    }
})();