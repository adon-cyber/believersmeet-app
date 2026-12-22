/* Calendar-aware seasonal accents for the BelieversMeet workspace shell. */
(function () {
    'use strict';

    function easterSunday(year) {
        const a = year % 19;
        const b = Math.floor(year / 100);
        const c = year % 100;
        const d = Math.floor(b / 4);
        const e = b % 4;
        const f = Math.floor((b + 8) / 25);
        const g = Math.floor((b - f + 1) / 3);
        const h = (19 * a + b - d - g + 15) % 30;
        const i = Math.floor(c / 4);
        const k = c % 4;
        const l = (32 + 2 * e + 2 * i - h - k) % 7;
        const m = Math.floor((a + 11 * h + 22 * l) / 451);
        const month = Math.floor((h + l - 7 * m + 114) / 31);
        const day = ((h + l - 7 * m + 114) % 31) + 1;
        return new Date(year, month - 1, day);
    }

    function dayDifference(a, b) {
        const first = new Date(a.getFullYear(), a.getMonth(), a.getDate()).getTime();
        const second = new Date(b.getFullYear(), b.getMonth(), b.getDate()).getTime();
        return Math.round((first - second) / 86400000);
    }

    function resolveSeason(date = new Date()) {
        const parts = new Intl.DateTimeFormat('en-GB', {
            timeZone: 'Africa/Kampala', year: 'numeric', month: '2-digit', day: '2-digit'
        }).formatToParts(date);
        const year = Number(parts.find(part => part.type === 'year')?.value);
        const month = Number(parts.find(part => part.type === 'month')?.value) - 1;
        const day = Number(parts.find(part => part.type === 'day')?.value);
        const seasonDate = new Date(year, month, day);
        if ((month === 11 && day >= 27) || (month === 0 && day <= 7)) {
            return { id: 'new-year', label: 'A new year of hope', message: 'May this season bring renewed purpose, fellowship and fresh beginnings.', icon: 'fa-sun' };
        }
        if ((month === 10 && day >= 30) || (month === 11 && day <= 26)) {
            return { id: 'christmas', label: 'Christmas season', message: 'Celebrating the joy of Christmas, generosity and togetherness.', icon: 'fa-star' };
        }

        const easter = easterSunday(year);
        const fromEaster = dayDifference(seasonDate, easter);
        if (fromEaster === -2 || fromEaster === -1 || fromEaster === 0 || fromEaster === 1) {
            return { id: 'easter', label: 'Easter season', message: 'A season of hope, renewal and new life.', icon: 'fa-dove' };
        }
        if (fromEaster === 49) {
            return { id: 'pentecost', label: 'Pentecost', message: 'Celebrating faith, unity and the life of the Church.', icon: 'fa-fire-flame-curved' };
        }
        if (fromEaster >= -46 && fromEaster <= -3) {
            return { id: 'lent', label: 'Lenten season', message: 'A season for reflection, prayer and renewed devotion.', icon: 'fa-hands-praying' };
        }
        return null;
    }

    function ensureStylesheet() {
        if (document.getElementById('bm-seasonal-ambiance-css')) return;
        const link = document.createElement('link');
        link.id = 'bm-seasonal-ambiance-css';
        link.rel = 'stylesheet';
        link.href = 'css/seasonal-ambiance.css?v=20261222-seasons-v1';
        document.head.appendChild(link);
    }

    function mount(root = document) {
        if (!root?.querySelector) return;
        ensureStylesheet();
        const header = root.querySelector('.bm-workspace-topbar');
        if (!header || root.querySelector('.bm-seasonal-banner')) return;
        const season = resolveSeason();
        if (!season) return;

        const banner = document.createElement('div');
        banner.className = 'bm-seasonal-banner';
        banner.dataset.season = season.id;
        banner.setAttribute('role', 'note');

        const icon = document.createElement('span');
        icon.className = 'bm-seasonal-banner-icon';
        const glyph = document.createElement('i');
        glyph.className = 'fas ' + season.icon;
        glyph.setAttribute('aria-hidden', 'true');
        icon.appendChild(glyph);

        const copy = document.createElement('div');
        copy.className = 'bm-seasonal-banner-copy';
        const title = document.createElement('strong');
        title.textContent = season.label;
        const message = document.createElement('span');
        message.textContent = season.message;
        copy.append(title, message);
        banner.append(icon, copy);
        header.insertAdjacentElement('afterend', banner);
    }

    window.BelieversMeetSeasonalAmbiance = Object.freeze({ mount, resolveSeason });
    if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', () => mount(document), { once: true });
    } else {
        mount(document);
    }
})();