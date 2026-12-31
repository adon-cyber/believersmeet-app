(function () {
  'use strict';

  const state = {
    client: null,
    options: [],
    selectedOrganizationId: null,
    report: null,
    activity: null,
    reportMonths: 6,
    loading: false
  };

  const el = (id) => document.getElementById(id);

  function escapeHtml(value) {
    return String(value ?? '').replace(/[&<>"']/g, (character) => ({
      '&': '&amp;',
      '<': '&lt;',
      '>': '&gt;',
      '"': '&quot;',
      "'": '&#39;'
    })[character]);
  }

  function numberFormat(value) {
    if (value == null || value === '') return '—';
    if (typeof value === 'string' && /\d+\s*[–-]\s*\d+/.test(value)) return value;
    return new Intl.NumberFormat().format(Number(value || 0));
  }

  function bucketLowerBound(value) {
    const match = /^(\d+)/.exec(String(value ?? '').replace(/,/g, ''));
    return match ? Number(match[1]) : 0;
  }

  function showError(message) {
    el('intelligence-loading').classList.add('hidden');
    el('intelligence-workspace').classList.add('hidden');
    el('intelligence-error-message').textContent = message;
    el('intelligence-error').classList.remove('hidden');
  }

  function showFeedback(message, type = 'success') {
    const target = el('intelligence-feedback');
    target.textContent = message;
    target.classList.remove(
      'hidden',
      'border-emerald-200', 'bg-emerald-50', 'text-emerald-900',
      'border-red-200', 'bg-red-50', 'text-red-800'
    );
    if (type === 'error') {
      target.classList.add('border-red-200', 'bg-red-50', 'text-red-800');
    } else {
      target.classList.add('border-emerald-200', 'bg-emerald-50', 'text-emerald-900');
    }
  }

  function renderOrganizationOptions() {
    const select = el('intelligence-organization');
    select.innerHTML = state.options.map((option) =>
      '<option value="' + escapeHtml(option.organization_id) + '">' +
        escapeHtml(option.organization_name || 'Organization') +
      '</option>'
    ).join('');

    if (state.options.length) {
      state.selectedOrganizationId = state.options[0].organization_id;
      select.value = state.selectedOrganizationId;
    }
  }

  function metricCard(title, value, note, suppressed, icon) {
    const display = suppressed
      ? '<span class="text-base font-extrabold text-amber-800">Suppressed</span>'
      : '<span class="bm-intel-metric-value">' + escapeHtml(value) + '</span>';
    const detail = suppressed
      ? 'This cohort is below the privacy threshold.'
      : note;
    return '<article class="bm-intel-metric">' +
      '<div class="mb-3 flex items-center justify-between gap-3">' +
        '<p class="bm-intel-label">' + escapeHtml(title) + '</p>' +
        '<span class="flex h-9 w-9 items-center justify-center rounded-xl bg-slate-100 text-slate-600"><i class="fa-solid ' + escapeHtml(icon) + '" aria-hidden="true"></i></span>' +
      '</div>' +
      '<div class="min-h-9">' + display + '</div>' +
      '<p class="bm-intel-muted mt-2">' + escapeHtml(detail) + '</p>' +
    '</article>';
  }

  function renderOverview(report) {
    const overview = report?.overview || {};
    const cards = [
      metricCard(
        'Approved branches',
        numberFormat(overview.approved_branches),
        'Active, approved branches in this organization.',
        false,
        'fa-building'
      ),
      metricCard(
        'Active members',
        numberFormat(overview.active_members),
        'Unique active people across the network, deduplicated across branches.',
        overview.active_members_suppressed === true,
        'fa-users'
      ),
      metricCard(
        'Groups',
        numberFormat(overview.groups),
        'Groups across approved branches. Totals below three are hidden.',
        overview.groups_suppressed === true,
        'fa-people-group'
      ),
      metricCard(
        'Group participants',
        numberFormat(overview.group_participants),
        'Distinct eligible members in approved Groups.',
        overview.group_participants_suppressed === true,
        'fa-user-group'
      ),
      metricCard(
        'Attendance participants · 90 days',
        numberFormat(overview.attendance_participants_90d),
        'Distinct active members marked present or late in closed sessions.',
        overview.attendance_participants_suppressed === true,
        'fa-clipboard-check'
      ),
      metricCard(
        'Present/late share',
        overview.attendance_mark_share_percent == null
          ? '—'
          : Math.round(Number(overview.attendance_mark_share_percent)) + '%, rounded',
        'Share of recorded marks that were present or late; not a roster attendance rate.',
        overview.attendance_marks_suppressed === true,
        'fa-chart-pie'
      ),
      metricCard(
        'Closed sessions · 90 days',
        numberFormat(overview.attendance_sessions_90d),
        'Sessions with recorded attendance, across the network.',
        overview.attendance_participants_suppressed === true,
        'fa-calendar-check'
      )
    ];
    el('intelligence-overview').innerHTML = cards.join('');
  }

  function renderActivityOverview(activity) {
    const events = activity?.events || {};
    const programmes = activity?.programmes || {};
    const cards = [
      metricCard(
        'Events · past 90 days',
        numberFormat(events.events_past_90d),
        'Event records scheduled in the past 90 days. Counts below three are hidden.',
        events.events_past_90d_suppressed === true,
        'fa-calendar-check'
      ),
      metricCard(
        'Confirmed member registrants · past 90 days',
        numberFormat(events.member_registrants_past_90d),
        'Eligible members with free registrations or completed and issued paid tickets; not check-in attendance.',
        events.member_registrants_past_90d_suppressed === true,
        'fa-ticket'
      ),
      metricCard(
        'Upcoming events · 90 days',
        numberFormat(events.events_upcoming_90d),
        'Event records scheduled within the next 90 days. Counts below three are hidden.',
        events.events_upcoming_90d_suppressed === true,
        'fa-calendar-plus'
      ),
      metricCard(
        'Confirmed member registrants · upcoming',
        numberFormat(events.member_registrants_upcoming_90d),
        'Eligible members with confirmed free or completed-and-issued paid registrations.',
        events.member_registrants_upcoming_90d_suppressed === true,
        'fa-users'
      ),
      metricCard(
        'Upcoming / recurring programmes',
        numberFormat(programmes.upcoming_programmes),
        'Dated future programmes and undated recurring programme records.',
        programmes.upcoming_programmes_suppressed === true,
        'fa-book-open'
      ),
      metricCard(
        'Programme RSVP participants',
        numberFormat(programmes.programme_rsvp_participants),
        'Distinct eligible members with an active “attending” RSVP; an interest signal, not attendance proof.',
        programmes.programme_rsvp_participants_suppressed === true,
        'fa-people-group'
      )
    ];
    el('intelligence-activity-overview').innerHTML = cards.join('');
  }

  function monthLabel(value) {
    const match = /^(\d{4})-(\d{2})$/.exec(String(value || ''));
    if (!match) return String(value || '');
    const date = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, 1));
    return date.toLocaleDateString([], { month: 'short', year: 'numeric', timeZone: 'UTC' });
  }

  function renderTrend(targetId, rows, valueKey, unitLabel) {
    const target = el(targetId);
    const items = Array.isArray(rows) ? rows : [];
    if (!items.length) {
      target.innerHTML = '<p class="text-sm text-slate-500">No trend data is available for this period.</p>';
      return;
    }

    const visibleValues = items
      .filter((item) => item.suppressed !== true && item[valueKey] != null)
      .map((item) => bucketLowerBound(item[valueKey]));
    const maximum = Math.max(1, ...visibleValues);

    target.innerHTML = items.map((item) => {
      const suppressed = item.suppressed === true || item[valueKey] == null;
      const value = suppressed ? null : bucketLowerBound(item[valueKey]);
      const width = suppressed ? 0 : Math.max(2, Math.round((value / maximum) * 100));
      const visual = suppressed
        ? '<span class="bm-intel-suppressed">Hidden</span>'
        : '<div class="bm-intel-track"><div class="bm-intel-fill" style="width:' + width + '%"></div></div>';
      const display = suppressed ? '—' : String(item[valueKey]);
      return '<div class="bm-intel-trend-row">' +
        '<span class="month">' + escapeHtml(monthLabel(item.month)) + '</span>' +
        '<div class="min-w-0">' + visual + '</div>' +
        '<span class="value" aria-label="' + escapeHtml(display + ' ' + unitLabel) + '">' + escapeHtml(display) + '</span>' +
      '</div>';
    }).join('');
  }

  function renderReport(report, activity) {
    state.report = report;
    state.activity = activity;
    renderOverview(report);
    renderActivityOverview(activity);

    renderTrend(
      'intelligence-membership-trend',
      report?.membership_trend,
      'new_members',
      'new active member joiners'
    );
    renderTrend(
      'intelligence-attendance-trend',
      report?.attendance_trend,
      'participants',
      'attendance participants'
    );

    const eventTrend = Array.isArray(activity?.event_trend) ? activity.event_trend : [];
    renderTrend(
      'intelligence-event-trend',
      eventTrend.map((item) => ({
        month: item.month,
        events_scheduled: item.events_scheduled,
        suppressed: item.events_suppressed
      })),
      'events_scheduled',
      'events scheduled'
    );
    renderTrend(
      'intelligence-event-registrant-trend',
      eventTrend.map((item) => ({
        month: item.month,
        member_registrants: item.member_registrants,
        suppressed: item.registrants_suppressed
      })),
      'member_registrants',
      'confirmed member registrants'
    );

    renderTrend(
      'intelligence-programme-trend',
      activity?.programme_trend,
      'programmes_published',
      'programmes published'
    );

    const asOf = report?.as_of ? new Date(report.as_of) : null;
    const generatedAt = asOf && !Number.isNaN(asOf.getTime())
      ? asOf.toLocaleString()
      : 'Generated successfully';
    const selectedOrganization = state.options.find(
      (option) => option.organization_id === state.selectedOrganizationId
    );
    const organizationName = selectedOrganization?.organization_name || 'Organization';

    el('intelligence-as-of').textContent =
      'Report generated ' + generatedAt + ' · ' + state.reportMonths + '-month trend period';
    el('intelligence-print-organization').textContent = organizationName;
    el('intelligence-print-period').textContent = 'Last ' + state.reportMonths + ' months';
    el('intelligence-print-generated').textContent = 'Generated ' + generatedAt;
    el('intelligence-print').disabled = false;
  }

  async function loadReport() {
    if (!state.selectedOrganizationId || state.loading) return;
    state.loading = true;
    const refresh = el('intelligence-refresh');
    const organizationSelect = el('intelligence-organization');
    const periodSelect = el('intelligence-report-months');
    const printButton = el('intelligence-print');
    refresh.disabled = true;
    organizationSelect.disabled = true;
    periodSelect.disabled = true;
    printButton.disabled = true;
    refresh.innerHTML = '<i class="fa-solid fa-circle-notch fa-spin mr-1" aria-hidden="true"></i> Refreshing…';
    el('intelligence-overview').innerHTML = '<p class="text-sm text-slate-500">Calculating organization-wide aggregates…</p>';
    el('intelligence-activity-overview').innerHTML = '<p class="text-sm text-slate-500">Calculating Event and Programme aggregates…</p>';

    try {
      const [summaryResult, activityResult] = await Promise.all([
        state.client.rpc('get_my_organization_intelligence', {
          p_organization_id: state.selectedOrganizationId,
          p_months: state.reportMonths
        }),
        state.client.rpc('get_my_organization_activity_intelligence', {
          p_organization_id: state.selectedOrganizationId,
          p_months: state.reportMonths
        })
      ]);
      if (summaryResult.error) throw summaryResult.error;
      if (activityResult.error) throw activityResult.error;
      if (!summaryResult.data?.overview || !activityResult.data?.events || !activityResult.data?.programmes) {
        throw new Error('The organization intelligence report was incomplete.');
      }
      renderReport(summaryResult.data, activityResult.data);
      el('intelligence-feedback').classList.add('hidden');
    } catch (error) {
      console.error('[organization-intelligence] report load failed:', error);
      el('intelligence-overview').innerHTML = '';
      el('intelligence-activity-overview').innerHTML = '';
      el('intelligence-print').disabled = true;
      showFeedback(
        'We could not load all organization intelligence sections. Check your current organization access and try again.',
        'error'
      );
    } finally {
      state.loading = false;
      refresh.disabled = false;
      organizationSelect.disabled = false;
      periodSelect.disabled = false;
      refresh.innerHTML = '<i class="fa-solid fa-rotate mr-1" aria-hidden="true"></i> Refresh';
    }
  }

  async function initialize() {
    let attempts = 0;
    while (!(window.sbClient || window.supabaseClient) && attempts < 30) {
      await new Promise((resolve) => setTimeout(resolve, 100));
      attempts++;
    }

    state.client = window.sbClient || window.supabaseClient;
    if (!state.client?.auth) {
      showError('The secure connection could not be initialized. Refresh and sign in again.');
      return;
    }

    try {
      const { data: authData, error: authError } = await state.client.auth.getUser();
      if (authError || !authData?.user) {
        window.location.replace('login.html');
        return;
      }

      const { data, error } = await state.client.rpc('list_my_organization_intelligence_options');
      if (error) throw error;
      state.options = Array.isArray(data) ? data : [];
      if (!state.options.length) {
        showError('Your account does not currently have an active Organization Owner, Administrator or Auditor assignment.');
        return;
      }

      renderOrganizationOptions();
      el('intelligence-organization').addEventListener('change', (event) => {
        state.selectedOrganizationId = event.target.value;
        void loadReport();
      });
      el('intelligence-report-months').addEventListener('change', (event) => {
        const nextPeriod = Number(event.target.value);
        if (![3, 6, 9, 12].includes(nextPeriod)) {
          event.target.value = String(state.reportMonths);
          return;
        }
        state.reportMonths = nextPeriod;
        void loadReport();
      });
      el('intelligence-refresh').addEventListener('click', () => { void loadReport(); });
      el('intelligence-print').addEventListener('click', () => {
        if (!state.report || !state.activity) {
          showFeedback('Load a complete report before printing.', 'error');
          return;
        }
        window.print();
      });

      el('intelligence-loading').classList.add('hidden');
      el('intelligence-workspace').classList.remove('hidden');
      await loadReport();
    } catch (error) {
      console.error('[organization-intelligence] initialization failed:', error);
      showError('Organization intelligence could not be initialized. The organization and branch intelligence services must be available in this environment.');
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', () => { void initialize(); }, { once: true });
  } else {
    void initialize();
  }
})();
