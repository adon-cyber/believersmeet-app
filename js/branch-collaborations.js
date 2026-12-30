(function () {
  'use strict';

  const state = {
    client: null,
    options: [],
    selectedOrganizationId: null,
    collaborations: [],
    closeAction: null,
    saving: false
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

  function humanize(value) {
    return String(value || '')
      .replace(/_/g, ' ')
      .replace(/\b\w/g, (character) => character.toUpperCase());
  }

  function showError(message) {
    el('collab-loading').classList.add('hidden');
    el('collab-workspace').classList.add('hidden');
    el('collab-error-message').textContent = message;
    el('collab-error').classList.remove('hidden');
  }

  function showFeedback(message, type = 'success') {
    const target = el('collab-feedback');
    target.textContent = message;
    target.classList.remove('hidden', 'border-emerald-200', 'bg-emerald-50', 'text-emerald-900',
      'border-red-200', 'bg-red-50', 'text-red-800');
    if (type === 'error') {
      target.classList.add('border-red-200', 'bg-red-50', 'text-red-800');
    } else {
      target.classList.add('border-emerald-200', 'bg-emerald-50', 'text-emerald-900');
    }
  }

  function currentOrganization() {
    return state.options.find((item) => item.organization_id === state.selectedOrganizationId) || null;
  }

  function currentBranches() {
    const organization = currentOrganization();
    return Array.isArray(organization?.branches) ? organization.branches : [];
  }

  function formatDate(value) {
    if (!value) return 'Date to be agreed';
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return 'Date to be agreed';
    return date.toLocaleString([], {
      year: 'numeric', month: 'short', day: 'numeric',
      hour: 'numeric', minute: '2-digit'
    });
  }

  function statusBadge(status) {
    const safeStatus = String(status || 'pending').toLowerCase();
    return '<span class="bm-collab-badge ' + escapeHtml(safeStatus) + '">' +
      escapeHtml(humanize(safeStatus)) + '</span>';
  }

  function renderOrganizationOptions() {
    const select = el('collab-organization');
    select.innerHTML = '<option value="">Choose an organization</option>' + state.options.map((option) =>
      '<option value="' + escapeHtml(option.organization_id) + '">' +
      escapeHtml(option.organization_name || 'Organization') +
      '</option>'
    ).join('');

    if (state.options.length === 1) {
      state.selectedOrganizationId = state.options[0].organization_id;
      select.value = state.selectedOrganizationId;
    } else {
      select.value = '';
    }
  }

  function renderBranchInputs() {
    const branches = currentBranches();
    const hostSelect = el('collab-host-branch');
    const hostBranches = branches.filter((branch) => branch.can_host === true);
    const previousHost = hostSelect.value;

    hostSelect.innerHTML = '<option value="">Choose a host branch</option>' + hostBranches.map((branch) =>
      '<option value="' + escapeHtml(branch.church_id) + '">' +
      escapeHtml(branch.branch_name || 'Branch') + '</option>'
    ).join('');

    if (hostBranches.some((branch) => branch.church_id === previousHost)) {
      hostSelect.value = previousHost;
    } else if (hostBranches.length === 1) {
      hostSelect.value = hostBranches[0].church_id;
    }

    renderPartnerBranches();
  }

  function renderPartnerBranches() {
    const selectedHost = el('collab-host-branch').value;
    const targets = currentBranches().filter((branch) => branch.church_id !== selectedHost);
    const container = el('collab-partner-branches');

    if (!selectedHost) {
      container.innerHTML = '<p class="text-sm text-slate-500">Choose a host branch first.</p>';
      return;
    }
    if (!targets.length) {
      container.innerHTML = '<p class="text-sm text-slate-500">No other approved branches are available in this organization.</p>';
      return;
    }

    container.innerHTML = targets.map((branch) => (
      '<label class="bm-collab-branch">' +
        '<input type="checkbox" name="collab-partner" value="' + escapeHtml(branch.church_id) + '">' +
        '<span><span class="block text-sm font-bold text-slate-800">' + escapeHtml(branch.branch_name || 'Branch') + '</span>' +
        '<span class="mt-1 block text-xs leading-5 text-slate-500">An eligible leader of this branch must approve the proposal.</span></span>' +
      '</label>'
    )).join('');
  }

  function renderCollaborations() {
    const container = el('collab-list');
    const filter = el('collab-filter').value;
    const rows = state.collaborations.filter((row) => filter === 'all' || row.status === filter);

    if (!rows.length) {
      container.innerHTML = '<div class="rounded-xl border border-dashed border-slate-300 bg-slate-50 px-5 py-8 text-center">' +
        '<div class="mx-auto flex h-11 w-11 items-center justify-center rounded-full bg-blue-100 text-blue-700"><i class="fa-solid fa-people-arrows-left-right"></i></div>' +
        '<h3 class="mt-3 text-sm font-extrabold text-slate-800">No collaboration proposals here yet</h3>' +
        '<p class="mt-1 text-xs leading-5 text-slate-500">Create a proposal above or check another status filter.</p>' +
      '</div>';
      return;
    }

    const branchMap = new Map(currentBranches().map((branch) => [branch.church_id, branch]));
    container.innerHTML = rows.map((row) => {
      const participants = Array.isArray(row.participants) ? row.participants : [];
      const host = branchMap.get(row.origin_church_id);
      const canClose = host?.can_host === true && ['pending', 'active'].includes(row.status);

      const participantMarkup = participants.map((participant) => {
        const branch = branchMap.get(participant.church_id);
        const canRespond = participant.participant_role === 'partner' &&
          participant.response_status === 'pending' &&
          branch?.can_respond === true &&
          row.status === 'pending' || (
            participant.participant_role === 'partner' &&
            participant.response_status === 'pending' &&
            branch?.can_respond === true &&
            row.status === 'active'
          );

        return '<div class="flex flex-col gap-2 rounded-lg border border-slate-100 bg-slate-50 px-3 py-3 sm:flex-row sm:items-center sm:justify-between">' +
          '<div class="min-w-0">' +
            '<p class="text-sm font-bold text-slate-800">' + escapeHtml(participant.branch_name || 'Branch') +
              (participant.participant_role === 'host' ? ' <span class="text-xs font-medium text-blue-700">· Host</span>' : '') +
            '</p>' +
            '<p class="mt-1 text-xs text-slate-500">' + escapeHtml(humanize(participant.response_status)) + '</p>' +
          '</div>' +
          (canRespond ? '<div class="flex flex-wrap gap-2">' +
            '<button type="button" class="bm-collab-button primary" data-collab-action="accept" data-collaboration-id="' + escapeHtml(row.collaboration_id) + '" data-church-id="' + escapeHtml(participant.church_id) + '">Accept</button>' +
            '<button type="button" class="bm-collab-button danger" data-collab-action="decline" data-collaboration-id="' + escapeHtml(row.collaboration_id) + '" data-church-id="' + escapeHtml(participant.church_id) + '">Decline</button>' +
          '</div>' : statusBadge(participant.response_status)) +
        '</div>';
      }).join('');

      const closeButtons = canClose
        ? '<div class="bm-collab-actions flex flex-wrap gap-2 pt-2">' +
            (row.status === 'active'
              ? '<button type="button" class="bm-collab-button primary" data-collab-action="complete" data-collaboration-id="' + escapeHtml(row.collaboration_id) + '"><i class="fa-solid fa-check mr-1"></i> Mark completed</button>'
              : '') +
            '<button type="button" class="bm-collab-button danger" data-collab-action="cancel" data-collaboration-id="' + escapeHtml(row.collaboration_id) + '"><i class="fa-solid fa-ban mr-1"></i> Cancel proposal</button>' +
          '</div>'
        : '';

      return '<article class="rounded-xl border border-slate-200 bg-white p-4 sm:p-5">' +
        '<div class="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">' +
          '<div class="min-w-0">' +
            '<div class="mb-2 flex flex-wrap items-center gap-2">' +
              statusBadge(row.status) +
              '<span class="text-xs font-bold uppercase tracking-wide text-slate-500">' + escapeHtml(humanize(row.category)) + '</span>' +
            '</div>' +
            '<h3 class="text-lg font-extrabold text-slate-950">' + escapeHtml(row.title) + '</h3>' +
            '<p class="mt-1 text-sm leading-6 text-slate-600">' + escapeHtml(row.summary) + '</p>' +
          '</div>' +
          '<div class="shrink-0 rounded-lg bg-slate-50 px-3 py-2 text-xs text-slate-600">' +
            '<span class="block font-bold text-slate-800">Host branch</span>' + escapeHtml(row.origin_branch_name || 'Branch') +
          '</div>' +
        '</div>' +
        '<div class="mt-4 grid gap-2 rounded-lg bg-blue-50/70 px-3 py-3 text-xs text-blue-950 sm:grid-cols-2">' +
          '<p><i class="fa-regular fa-calendar mr-1"></i><strong>Starts:</strong> ' + escapeHtml(formatDate(row.starts_at)) + '</p>' +
          '<p><i class="fa-regular fa-calendar-check mr-1"></i><strong>Ends:</strong> ' + escapeHtml(formatDate(row.ends_at)) + '</p>' +
        '</div>' +
        '<div class="mt-4">' +
          '<div class="mb-2 flex items-center justify-between gap-2">' +
            '<h4 class="text-xs font-extrabold uppercase tracking-wider text-slate-500">Branch responses</h4>' +
            '<span class="text-xs text-slate-500">' + participants.length + ' branch' + (participants.length === 1 ? '' : 'es') + '</span>' +
          '</div>' +
          '<div class="space-y-2">' + participantMarkup + '</div>' +
        '</div>' +
        closeButtons +
      '</article>';
    }).join('');
  }

  async function loadCollaborations() {
    if (!state.selectedOrganizationId) {
      state.collaborations = [];
      renderCollaborations();
      return;
    }
    const { data, error } = await state.client.rpc('list_my_branch_collaborations', {
      p_organization_id: state.selectedOrganizationId,
      p_limit: 100
    });
    if (error) throw error;
    state.collaborations = Array.isArray(data) ? data : [];
    renderCollaborations();
  }

  async function selectOrganization(organizationId) {
    state.selectedOrganizationId = organizationId || null;
    renderBranchInputs();
    if (!organizationId) {
      state.collaborations = [];
      renderCollaborations();
      return;
    }
    el('collab-list').innerHTML = '<p class="text-sm text-slate-500"><i class="fa-solid fa-circle-notch fa-spin mr-2"></i>Loading collaboration proposals…</p>';
    try {
      await loadCollaborations();
    } catch (error) {
      console.error('[branch-collaborations] list load failed:', error);
      showFeedback('We could not load collaboration proposals. Refresh the page or try again.', 'error');
      el('collab-list').innerHTML = '<p class="text-sm text-slate-500">Collaboration proposals could not be loaded.</p>';
    }
  }

  async function submitCreate(event) {
    event.preventDefault();
    if (state.saving) return;

    const hostId = el('collab-host-branch').value;
    const partnerIds = Array.from(document.querySelectorAll('input[name="collab-partner"]:checked'))
      .map((input) => input.value);
    const title = el('collab-title').value.trim();
    const summary = el('collab-summary').value.trim();
    const startValue = el('collab-start').value;
    const endValue = el('collab-end').value;

    if (!state.selectedOrganizationId || !hostId) {
      showFeedback('Choose an organization and a host branch before sending the proposal.', 'error');
      return;
    }
    if (partnerIds.length < 1 || partnerIds.length > 19) {
      showFeedback('Choose between one and nineteen partner branches.', 'error');
      return;
    }
    if (title.length < 5 || title.length > 120 || summary.length < 10 || summary.length > 2000) {
      showFeedback('Check the title and description lengths before sending the proposal.', 'error');
      return;
    }

    let startsAt = null;
    let endsAt = null;
    try {
      startsAt = startValue ? new Date(startValue).toISOString() : null;
      endsAt = endValue ? new Date(endValue).toISOString() : null;
    } catch (_) {
      showFeedback('Enter a valid proposed start and end date.', 'error');
      return;
    }
    if (startsAt && endsAt && new Date(endsAt) <= new Date(startsAt)) {
      showFeedback('The proposed end must be after the proposed start.', 'error');
      return;
    }

    const button = el('collab-create-submit');
    state.saving = true;
    button.disabled = true;
    button.textContent = 'Sending proposal…';
    try {
      const { data, error } = await state.client.rpc('create_my_branch_collaboration', {
        p_organization_id: state.selectedOrganizationId,
        p_origin_church_id: hostId,
        p_title: title,
        p_summary: summary,
        p_category: el('collab-category').value,
        p_partner_church_ids: partnerIds,
        p_starts_at: startsAt,
        p_ends_at: endsAt
      });
      if (error) throw error;
      el('collab-create-form').reset();
      renderBranchInputs();
      await loadCollaborations();
      showFeedback('Your collaboration proposal has been sent to ' + Number(data?.partner_count || partnerIds.length) + ' partner branch(es).');
    } catch (error) {
      console.error('[branch-collaborations] create failed:', error);
      showFeedback('We could not send this proposal. Check your host branch access, partner branches and details, then try again.', 'error');
    } finally {
      state.saving = false;
      button.disabled = false;
      button.innerHTML = '<i class="fa-solid fa-paper-plane mr-1" aria-hidden="true"></i> Send collaboration proposal';
    }
  }

  async function respond(collaborationId, churchId, decision, button) {
    if (state.saving) return;
    if (decision === 'decline' && !window.confirm('Decline this collaboration invitation for your branch?')) return;

    state.saving = true;
    if (button) {
      button.disabled = true;
      button.textContent = decision === 'accept' ? 'Accepting…' : 'Declining…';
    }
    try {
      const { error } = await state.client.rpc('respond_to_my_branch_collaboration', {
        p_collaboration_id: collaborationId,
        p_church_id: churchId,
        p_decision: decision
      });
      if (error) throw error;
      await loadCollaborations();
      showFeedback(decision === 'accept'
        ? 'Your branch accepted the collaboration invitation.'
        : 'Your branch declined the collaboration invitation.');
    } catch (error) {
      console.error('[branch-collaborations] response failed:', error);
      showFeedback('We could not record your branch response. Check that the invitation is still pending and that you have branch access.', 'error');
      if (button) {
        button.disabled = false;
        button.textContent = decision === 'accept' ? 'Accept' : 'Decline';
      }
    } finally {
      state.saving = false;
    }
  }

  function openCloseDialog(collaborationId, action) {
    state.closeAction = { collaborationId, action };
    el('collab-close-title').textContent = action === 'complete' ? 'Complete collaboration' : 'Cancel collaboration';
    el('collab-close-description').textContent = action === 'complete'
      ? 'Record why this collaboration is being marked complete.'
      : 'Record why this collaboration proposal is being cancelled. Pending partner invitations will be withdrawn.';
    el('collab-close-reason').value = '';
    el('collab-close-error').textContent = '';
    el('collab-close-error').classList.add('hidden');
    el('collab-close-submit').textContent = action === 'complete' ? 'Confirm completion' : 'Confirm cancellation';
    el('collab-close-dialog').showModal();
  }

  async function submitClose(event) {
    event.preventDefault();
    if (state.saving || !state.closeAction) return;
    const reason = el('collab-close-reason').value.trim();
    if (reason.length < 10 || reason.length > 500) {
      el('collab-close-error').textContent = 'Enter a reason between 10 and 500 characters.';
      el('collab-close-error').classList.remove('hidden');
      return;
    }

    const button = el('collab-close-submit');
    state.saving = true;
    button.disabled = true;
    button.textContent = 'Saving…';
    try {
      const { error } = await state.client.rpc('finish_my_branch_collaboration', {
        p_collaboration_id: state.closeAction.collaborationId,
        p_action: state.closeAction.action,
        p_reason: reason
      });
      if (error) throw error;
      el('collab-close-dialog').close();
      await loadCollaborations();
      showFeedback(state.closeAction.action === 'complete'
        ? 'The collaboration has been marked complete.'
        : 'The collaboration proposal has been cancelled.');
      state.closeAction = null;
    } catch (error) {
      console.error('[branch-collaborations] close action failed:', error);
      el('collab-close-error').textContent = 'We could not update this collaboration. Check its current status and your host branch access, then try again.';
      el('collab-close-error').classList.remove('hidden');
    } finally {
      state.saving = false;
      button.disabled = false;
      button.textContent = state.closeAction?.action === 'complete' ? 'Confirm completion' : 'Confirm cancellation';
    }
  }

  function bindEvents() {
    el('collab-organization').addEventListener('change', (event) => {
      void selectOrganization(event.target.value);
    });
    el('collab-host-branch').addEventListener('change', renderPartnerBranches);
    el('collab-filter').addEventListener('change', renderCollaborations);
    el('collab-create-form').addEventListener('submit', submitCreate);
    el('collab-list').addEventListener('click', (event) => {
      const button = event.target.closest('[data-collab-action]');
      if (!button) return;
      const action = button.dataset.collabAction;
      if (action === 'accept' || action === 'decline') {
        void respond(button.dataset.collaborationId, button.dataset.churchId, action, button);
      } else if (action === 'complete' || action === 'cancel') {
        openCloseDialog(button.dataset.collaborationId, action);
      }
    });
    el('collab-close-form').addEventListener('submit', submitClose);
    el('collab-close-dismiss').addEventListener('click', () => el('collab-close-dialog').close());
    el('collab-close-cancel').addEventListener('click', () => el('collab-close-dialog').close());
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

      const { data, error } = await state.client.rpc('list_my_branch_collaboration_options');
      if (error) throw error;
      state.options = Array.isArray(data) ? data : [];
      if (!state.options.length) {
        showError('Your account does not currently have an active leadership assignment for an approved branch in an organization.');
        return;
      }

      renderOrganizationOptions();
      bindEvents();
      el('collab-loading').classList.add('hidden');
      el('collab-workspace').classList.remove('hidden');
      if (state.selectedOrganizationId) {
        await selectOrganization(state.selectedOrganizationId);
      }
    } catch (error) {
      console.error('[branch-collaborations] initialization failed:', error);
      showError('Branch collaboration access could not be loaded. This workspace requires the organization and branch collaboration services to be enabled.');
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', () => { void initialize(); }, { once: true });
  } else {
    void initialize();
  }
})();
