/* Permission-aware section navigation shared by Organization Governance and Network pages. */
(() => {
  'use strict';

  const PAGE_META = new Map([
    ['organization-governance.html', { pageClass: 'bm-org-page-governance' }],
    ['governance-audit.html', { pageClass: 'bm-org-page-history' }],
    ['branch-collaborations.html', { pageClass: 'bm-org-page-collaborations' }],
    ['organization-intelligence.html', { pageClass: 'bm-org-page-intelligence' }],
    ['organization-affiliations.html', { pageClass: 'bm-org-page-affiliations' }]
  ]);
  const SECTION_GROUPS = [
    { sidebarLabel: 'Organization Governance', title: 'Governance' },
    { sidebarLabel: 'Organization Network', title: 'Network tools' }
  ];
  const ALLOWED_PAGES = new Set(PAGE_META.keys());

  function currentPage() {
    return decodeURIComponent(window.location.pathname.split('/').pop() || '').toLowerCase();
  }

  function readAuthorizedGroups(sidebar) {
    return SECTION_GROUPS.map((group) => {
      const section = Array.from(sidebar.querySelectorAll('.bm-workspace-section')).find((item) => {
        const label = item.querySelector('summary span')?.textContent?.trim();
        return label === group.sidebarLabel;
      });
      if (!section) return { title: group.title, links: [] };

      const links = Array.from(section.querySelectorAll('.bm-workspace-section-items a.bm-workspace-link'))
        .filter((link) => ALLOWED_PAGES.has((link.getAttribute('href') || '').split('#')[0].toLowerCase()));
      return { title: group.title, links };
    }).filter((group) => group.links.length > 0);
  }

  function makeGroup(group, page) {
    const section = document.createElement('section');
    section.className = 'bm-org-workspace-nav-group';

    const heading = document.createElement('span');
    heading.className = 'bm-org-workspace-nav-group-title';
    heading.textContent = group.title;
    section.appendChild(heading);

    const links = document.createElement('div');
    links.className = 'bm-org-workspace-nav-links';

    group.links.forEach((source) => {
      const href = source.getAttribute('href');
      const target = (href || '').split('#')[0].toLowerCase();
      if (!ALLOWED_PAGES.has(target)) return;

      const anchor = document.createElement('a');
      anchor.className = 'bm-org-workspace-nav-link';
      anchor.setAttribute('href', href);

      const iconSource = source.querySelector('i');
      if (iconSource) {
        const icon = document.createElement('i');
        icon.className = Array.from(iconSource.classList).join(' ');
        icon.setAttribute('aria-hidden', 'true');
        anchor.appendChild(icon);
      }

      const label = document.createElement('span');
      label.textContent = source.querySelector('span')?.textContent?.trim() || source.textContent.trim();
      anchor.appendChild(label);

      if (target === page) {
        anchor.setAttribute('aria-current', 'page');
        anchor.classList.add('is-current');
      }
      links.appendChild(anchor);
    });

    section.appendChild(links);
    return section;
  }

  function mount() {
    const page = currentPage();
    const meta = PAGE_META.get(page);
    if (!meta) return false;

    const main = document.querySelector('main');
    const header = main?.querySelector(':scope > header');
    const sidebar = document.getElementById('bm-workspace-sidebar');
    if (!main || !header || !sidebar) return false;

    const groups = readAuthorizedGroups(sidebar);
    if (!groups.length) return false;

    document.body.classList.add('bm-org-workspace', meta.pageClass);
    document.getElementById('bm-organization-workspace-nav')?.remove();

    const shell = document.createElement('section');
    shell.id = 'bm-organization-workspace-nav';
    shell.className = 'bm-org-workspace-nav';
    shell.setAttribute('aria-label', 'Organization workspace navigation');

    const intro = document.createElement('div');
    intro.className = 'bm-org-workspace-nav-intro';
    intro.innerHTML = '<span class="bm-org-workspace-nav-eyebrow">BelieversMeet workspace</span><span class="bm-org-workspace-nav-title">Organization workspace</span><span class="bm-org-workspace-nav-description">Governance, oversight and collaboration</span>';
    shell.appendChild(intro);

    const nav = document.createElement('nav');
    nav.className = 'bm-org-workspace-nav-groups';
    nav.setAttribute('aria-label', 'Organization workspace pages');
    groups.forEach((group) => nav.appendChild(makeGroup(group, page)));
    shell.appendChild(nav);

    header.insertAdjacentElement('afterend', shell);

    // Overview keeps its in-page section anchors; History uses the shared
    // workspace navigation as its only page switcher to avoid duplicate tabs.
    const localNav = main.querySelector(':scope > nav[aria-label="Organization Governance sections"]');
    if (localNav && page === 'governance-audit.html') localNav.hidden = true;
    if (localNav && page === 'organization-governance.html') {
      const historyLink = localNav.querySelector('a[href="governance-audit.html"]');
      if (historyLink) historyLink.hidden = true;
    }

    return true;
  }

  function start() {
    if (mount()) return;
    const target = document.getElementById('navbar') || document.body;
    const observer = new MutationObserver(() => {
      if (mount()) observer.disconnect();
    });
    observer.observe(target, { childList: true, subtree: true });
    window.setTimeout(() => observer.disconnect(), 12000);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', start, { once: true });
  } else {
    start();
  }
})();
