/* P1-G aggregate reporting UI.
 * Uses only dedicated server-side aggregate RPCs. Never reads private attendance
 * or visitor tables and never downloads visitor contact details.
 */
(() => {
    'use strict';

    const el = id => document.getElementById(id);
    const numberText = value => Number(value || 0).toLocaleString();
    const localDateString = (date = new Date()) => {
        const local = new Date(date.getTime() - date.getTimezoneOffset() * 60000);
        return local.toISOString().slice(0, 10);
    };
    const addCalendarDays = (value, days) => {
        const [year, month, day] = value.split('-').map(Number);
        const date = new Date(Date.UTC(year, month - 1, day + days));
        return date.toISOString().slice(0, 10);
    };

    async function getClient() {
        for (let i = 0; i < 30; i++) {
            if (window.sbClient || window.supabaseClient) return window.sbClient || window.supabaseClient;
            await new Promise(resolve => setTimeout(resolve, 150));
        }
        return null;
    }

    function zonedMidnightToIso(dateValue, timeZone) {
        const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dateValue || '');
        if (!match) throw new Error('Choose both report dates.');
        const desired = Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3]), 0, 0, 0);
        const formatter = new Intl.DateTimeFormat('en-CA', {
            timeZone,
            year: 'numeric', month: '2-digit', day: '2-digit',
            hour: '2-digit', minute: '2-digit', second: '2-digit',
            hourCycle: 'h23'
        });
        let guess = desired;
        for (let attempt = 0; attempt < 6; attempt++) {
            const parts = Object.fromEntries(formatter.formatToParts(new Date(guess))
                .filter(part => part.type !== 'literal')
                .map(part => [part.type, part.value]));
            const represented = Date.UTC(
                Number(parts.year), Number(parts.month) - 1, Number(parts.day),
                Number(parts.hour), Number(parts.minute), Number(parts.second)
            );
            const delta = desired - represented;
            if (delta === 0) return new Date(guess).toISOString();
            guess += delta;
        }
        throw new Error('The selected church time-zone boundary could not be resolved. Check the time zone and date.');
    }

    function reportingWindow(prefix) {
        const from = el(prefix + '-from')?.value;
        const to = el(prefix + '-to')?.value;
        const timeZone = el(prefix + '-time-zone')?.value.trim();
        if (!from || !to || !timeZone) {
            throw new Error('Choose a start date, end date and the church IANA time zone.');
        }
        if (from > to) throw new Error('The report start date cannot be after the end date.');
        try {
            new Intl.DateTimeFormat('en-US', { timeZone }).format(new Date());
        } catch (_) {
            throw new Error('Enter a valid IANA time zone, such as Africa/Kampala.');
        }
        const fromIso = zonedMidnightToIso(from, timeZone);
        const toIso = zonedMidnightToIso(addCalendarDays(to, 1), timeZone);
        if (new Date(toIso) - new Date(fromIso) > 180 * 86400000) {
            throw new Error('The first release supports report periods of up to 180 days.');
        }
        return { from, to, timeZone, fromIso, toIso };
    }

    function setFeedback(id, message, isError = false) {
        const node = el(id);
        if (!node) return;
        node.textContent = message;
        node.className = 'mt-3 rounded-lg border px-3 py-2 text-xs ' +
            (isError ? 'border-rose-200 bg-rose-50 text-rose-800' : 'border-blue-100 bg-blue-50 text-blue-800');
        node.classList.remove('hidden');
    }

    function renderMetrics(container, definitions, data) {
        container.replaceChildren();
        definitions.forEach(([key, label, note]) => {
            const card = document.createElement('article');
            card.className = 'rounded-xl border border-slate-200 bg-slate-50 p-3';
            const title = document.createElement('span');
            title.className = 'block text-xs font-semibold text-slate-500';
            title.textContent = label;
            const value = document.createElement('strong');
            value.className = 'mt-1 block text-xl font-extrabold text-slate-900';
            value.textContent = numberText(data?.[key]);
            card.append(title, value);
            if (note) {
                const description = document.createElement('span');
                description.className = 'mt-1 block text-[10px] leading-4 text-slate-500';
                description.textContent = note;
                card.append(description);
            }
            container.append(card);
        });
    }

    function csvCell(value) {
        let text = String(value ?? '');
        // Prefix formula-like cells so spreadsheet applications treat them as text.
        // Quoting alone does not stop formulas from being evaluated by Excel/Sheets.
        if (/^[\u0000-\u0020\uFEFF]*[=+\-@]/.test(text)) {
            text = "'" + text;
        }
        return /[",\r\n]/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text;
    }
    function createCsvBlob(title, churchName, period, definitions, data) {
        const generated = new Intl.DateTimeFormat(undefined, {
            dateStyle: 'medium', timeStyle: 'short', timeZone: period.timeZone
        }).format(new Date());
        const rows = [
            ['Report', title],
            ['Church', churchName],
            ['From (church local)', period.from],
            ['To (church local, inclusive)', period.to],
            ['Time zone', period.timeZone],
            ['Generated at', generated],
            [],
            ['Metric', 'Value', 'Definition']
        ];
        definitions.forEach(([key, label, note]) => rows.push([label, numberText(data?.[key]), note || '']));
        return new Blob(['\uFEFF' + rows.map(row => row.map(csvCell).join(',')).join('\r\n')], {
            type: 'text/csv;charset=utf-8'
        });
    }

    function saveBlob(blob, filename) {
        const url = URL.createObjectURL(blob);
        const anchor = document.createElement('a');
        anchor.href = url;
        anchor.download = filename;
        document.body.append(anchor);
        anchor.click();
        anchor.remove();
        window.setTimeout(() => URL.revokeObjectURL(url), 1000);
    }

    function metricDefinitions(reportType) {
        if (reportType === 'attendance') return [
            ['session_count', 'Sessions', 'Sessions in authorised church/group scope.'],
            ['church_service_sessions', 'Church services', 'Authorised church-service sessions.'],
            ['small_group_sessions', 'Small groups', 'Authorised small-group sessions.'],
            ['present_count', 'Present', 'Stored member attendance marks.'],
            ['late_count', 'Late', 'Stored late attendance marks.'],
            ['excused_count', 'Excused', 'Stored excused attendance marks.'],
            ['absent_count', 'Absent', 'Stored absent attendance marks.'],
            ['anonymous_visitor_count', 'Anonymous visitors', 'Aggregate headcount only; not identified visitor profiles.']
        ];
        if (reportType === 'visitor_followup') return [
            ['consented_profiles_created', 'Consented profiles', 'Non-withdrawn, non-anonymised profiles created in the period.'],
            ['identified_visits', 'Identified visits', 'Consented visitor visit records in the period.'],
            ['service_visits', 'Service visits', 'Identified visits linked to service attendance.'],
            ['event_visits', 'Event visits', 'Identified event-attributed visits.'],
            ['other_visits', 'Other visits', 'Other identified visitor visits.'],
            ['returning_visitors', 'Returning visitors', 'Distinct consented profiles with an earlier visit before the period.'],
            ['active_assignments', 'Active assignments', 'Current active follow-up assignments.'],
            ['overdue_active_assignments', 'Overdue assignments', 'Current active assignments past their due time.'],
            ['completed_assignments', 'Completed assignments', 'Assignments completed in the period.'],
            ['declined_assignments', 'Declined assignments', 'Assignments declined in the period.'],
            ['follow_up_actions', 'Follow-up actions', 'Eligible follow-up activities recorded in the period.'],
            ['contact_attempts', 'Contact attempts', 'Recorded contact-attempt actions.'],
            ['contacted_actions', 'Contacted', 'Recorded successful-contact actions.'],
            ['meetings_scheduled', 'Meetings scheduled', 'Recorded meeting-scheduled actions.'],
            ['member_links', 'Member links', 'Verified visitor-to-member links completed in the period.'],
            ['consent_withdrawals', 'Consent withdrawals', 'Consent withdrawal events in the period.'],
            ['retention_anonymizations', 'Retention anonymisations', 'Retention anonymisation events in the period.']
        ];
        return [
            ['active_assignments', 'Your active assignments', 'Current assignments belonging to your profile.'],
            ['overdue_active_assignments', 'Your overdue assignments', 'Your active assignments past their due time.'],
            ['due_in_next_seven_days', 'Due in seven days', 'Your active assignments due within the next seven days.'],
            ['completed_assignments', 'Completed by you', 'Your assignments completed in the period.'],
            ['declined_assignments', 'Declined by you', 'Your assignments declined in the period.'],
            ['follow_up_actions', 'Your follow-up actions', 'Eligible actions recorded by your profile.'],
            ['contact_attempts', 'Your contact attempts', 'Your recorded contact-attempt actions.'],
            ['contacted_actions', 'Successful contacts', 'Your recorded successful-contact actions.'],
            ['meetings_scheduled', 'Meetings scheduled', 'Your recorded meeting-scheduled actions.']
        ];
    }

    async function init() {
        const attendanceSurface = el('attendance-report-section');
        const visitorSurface = el('visitor-report-workspace');
        if (!attendanceSurface && !visitorSurface) return;

        const client = await getClient();
        if (!client) return;
        const { data: { user }, error: authError } = await client.auth.getUser();
        if (authError || !user) return;
        const { data: profile, error: profileError } = await client.from('profiles')
            .select('id,church_id,role,status,is_blocked')
            .eq('id', user.id).maybeSingle();
        if (profileError || !profile || profile.status !== 'active' || profile.is_blocked === true) return;

        const sharedBranchContext = await (window.BelieversMeetBranchContextReady || Promise.resolve(null));
        const churchId = sharedBranchContext
            ? (sharedBranchContext.getSelectedBranchId?.() || null)
            : (profile.church_id || null);
        const { data: church } = churchId
            ? await client.from('churches').select('name').eq('id', churchId).maybeSingle()
            : { data: null };
        const churchName = church?.name || 'Your church';

        if (attendanceSurface && churchId) {
            attendanceSurface.classList.remove('hidden');
            const from = localDateString(new Date(Date.now() - 29 * 86400000));
            const to = localDateString();
            el('attendance-report-from').value = from;
            el('attendance-report-to').value = to;
            let latest = null;
            let period = null;
            let definitions = metricDefinitions('attendance');

            el('attendance-report-generate').addEventListener('click', async () => {
                const button = el('attendance-report-generate');
                button.disabled = true;
                try {
                    period = reportingWindow('attendance-report');
                    const sessionType = el('attendance-report-session-type').value || null;
                    const { data, error } = await client.rpc('get_church_attendance_report', {
                        p_church_id: churchId,
                        p_from: period.fromIso,
                        p_to: period.toIso,
                        p_session_type: sessionType
                    });
                    if (error) throw error;
                    latest = Array.isArray(data) ? data[0] : data;
                    if (!latest) throw new Error('The attendance report returned no result.');
                    definitions = metricDefinitions('attendance');
                    renderMetrics(el('attendance-report-metrics'), definitions, latest);
                    el('attendance-report-export').disabled = false;
                    setFeedback('attendance-report-feedback',
                        'Report ready for ' + period.from + ' to ' + period.to + ' (' + period.timeZone + ').');
                } catch (error) {
                    latest = null;
                    el('attendance-report-export').disabled = true;
                    setFeedback('attendance-report-feedback', error?.message || 'Could not generate attendance report.', true);
                } finally { button.disabled = false; }
            });

            el('attendance-report-export').addEventListener('click', async () => {
                if (!latest || !period) return;
                const button = el('attendance-report-export');
                button.disabled = true;
                try {
                    const { error } = await client.rpc('record_attendance_report_export', {
                        p_church_id: churchId,
                        p_from: period.fromIso,
                        p_to: period.toIso,
                        p_session_type: el('attendance-report-session-type').value || null,
                        p_row_count: definitions.length
                    });
                    if (error) throw error;
                    saveBlob(createCsvBlob('Attendance summary', churchName, period, definitions, latest),
                        'believersmeet-attendance-' + period.from + '-to-' + period.to + '.csv');
                    setFeedback('attendance-report-feedback', 'Aggregate CSV downloaded. The export was recorded in the church audit log.');
                } catch (error) {
                    setFeedback('attendance-report-feedback', error?.message || 'The export could not be audited; no file was downloaded.', true);
                } finally { button.disabled = false; }
            });
        }

        if (visitorSurface && !['super_admin', 'super-admin'].includes(String(profile.role || '').toLowerCase())) {
            const isMissingRpc = error => {
                const code = String(error?.code || '');
                const message = String(error?.message || '');
                return ['42883', 'PGRST202'].includes(code) ||
                    /function .* does not exist|could not find the function/i.test(message);
            };

            const [adminOptionsResult, workerOptionsResult] = await Promise.all([
                client.rpc('get_my_visitor_admin_branch_options'),
                client.rpc('get_my_visitor_followup_branch_options')
            ]);
            const adminOptions = !adminOptionsResult.error && Array.isArray(adminOptionsResult.data)
                ? adminOptionsResult.data.filter(option => option?.branch_id && option?.branch_name)
                : [];
            const workerOptions = !workerOptionsResult.error && Array.isArray(workerOptionsResult.data)
                ? workerOptionsResult.data.filter(option => option?.branch_id && option?.branch_name)
                : [];

            let reportType = null;
            let reportBranches = [];
            let branchAwareReporting = false;
            let legacyPrimaryReporting = false;

            if (adminOptions.length) {
                reportType = 'visitor_followup';
                reportBranches = adminOptions;
                branchAwareReporting = true;
            } else if (workerOptions.length) {
                reportType = 'my_visitor_followup';
                reportBranches = workerOptions;
                branchAwareReporting = true;
            } else if (isMissingRpc(adminOptionsResult.error) && isMissingRpc(workerOptionsResult.error)) {
                // Older P1-only installations retain their original primary-branch
                // reports until the M2.4-G2 reporting overloads are deployed.
                reportType = profile.role === 'church_admin'
                    ? 'visitor_followup' : 'my_visitor_followup';
                legacyPrimaryReporting = true;
            } else if (!workerOptionsResult.error && isMissingRpc(adminOptionsResult.error) && workerOptions.length === 0) {
                // A partial rollout may have worker options but no Visitor Admin
                // options; the personal report remains safe on the original branch.
                reportType = 'my_visitor_followup';
                legacyPrimaryReporting = true;
            } else if (!adminOptionsResult.error && isMissingRpc(workerOptionsResult.error) && !adminOptions.length) {
                reportType = 'my_visitor_followup';
                legacyPrimaryReporting = true;
            } else if (adminOptionsResult.error && !isMissingRpc(adminOptionsResult.error)) {
                setFeedback('visitor-report-feedback', 'Visitor report permissions could not be verified. Please refresh and try again.', true);
            } else if (workerOptionsResult.error && !isMissingRpc(workerOptionsResult.error) && !adminOptions.length) {
                setFeedback('visitor-report-feedback', 'Your follow-up report permissions could not be verified. Please refresh and try again.', true);
            }

            if (reportType) {
                visitorSurface.classList.remove('hidden');
                const title = reportType === 'visitor_followup'
                    ? (branchAwareReporting ? 'Branch visitor & follow-up report' : 'Church visitor & follow-up report')
                    : 'My follow-up workload report';
                el('visitor-report-heading').textContent = title;
                el('visitor-report-description').textContent = reportType === 'visitor_followup'
                    ? 'Branch-wide aggregate totals only. Visitor contact details and notes are never included.'
                    : 'Your own assigned follow-up workload for the selected branch only. Other workers’ assignments and activity are excluded.';
                el('visitor-report-export').textContent = 'Download aggregate CSV';
                el('visitor-report-from').value = localDateString(new Date(Date.now() - 29 * 86400000));
                el('visitor-report-to').value = localDateString();

                const storageKey = reportType === 'visitor_followup'
                    ? 'bmActiveVisitorBranch:v1:' + user.id
                    : 'bmActiveVisitorWorkerBranch:v1:' + user.id;
                let preferredBranchId = null;
                try { preferredBranchId = window.localStorage.getItem(storageKey); } catch (_) {}
                let selectedBranch = reportBranches.find(option => option.branch_id === preferredBranchId) ||
                    reportBranches.find(option => option.is_primary === true) ||
                    reportBranches[0] || null;
                let reportChurchId = branchAwareReporting
                    ? (selectedBranch?.branch_id || null)
                    : profile.church_id;
                let reportChurchName = branchAwareReporting
                    ? (selectedBranch?.branch_name || churchName)
                    : churchName;
                let latest = null;
                let period = null;
                let definitions = metricDefinitions(reportType);

                const branchHost = el('visitor-report-branch-context');
                const branchSelect = el('visitor-report-branch-select');
                const persistBranch = option => {
                    try {
                        if (option) window.localStorage.setItem(storageKey, option.branch_id);
                    } catch (_) {}
                };
                const renderBranchOptions = () => {
                    if (!branchAwareReporting || !branchHost || !branchSelect || reportBranches.length <= 1) {
                        branchHost?.classList.add('hidden');
                        return;
                    }
                    branchSelect.replaceChildren();
                    const groups = new Map();
                    reportBranches.forEach(option => {
                        const groupKey = option.organization_id || 'organization';
                        if (!groups.has(groupKey)) groups.set(groupKey, {
                            name: option.organization_name || 'Your organization',
                            branches: []
                        });
                        groups.get(groupKey).branches.push(option);
                    });
                    groups.forEach(group => {
                        const optgroup = document.createElement('optgroup');
                        optgroup.label = group.name;
                        group.branches.forEach(option => {
                            const item = document.createElement('option');
                            item.value = option.branch_id;
                            item.textContent = option.branch_name;
                            optgroup.appendChild(item);
                        });
                        branchSelect.appendChild(optgroup);
                    });
                    branchSelect.value = selectedBranch?.branch_id || '';
                    branchHost.classList.remove('hidden');
                };
                const branchChanged = option => {
                    selectedBranch = option;
                    reportChurchId = option?.branch_id || null;
                    reportChurchName = option?.branch_name || churchName;
                    persistBranch(option);
                    latest = null;
                    el('visitor-report-export').disabled = true;
                    el('visitor-report-metrics').replaceChildren();
                    setFeedback('visitor-report-feedback',
                        'Branch changed. Generate a new report for ' + reportChurchName + '.');
                };
                renderBranchOptions();

                branchSelect?.addEventListener('change', () => {
                    const option = reportBranches.find(item => item.branch_id === branchSelect.value);
                    if (option) branchChanged(option);
                });

                // Keep the report aligned when the main Visitor CRM selector changes.
                window.addEventListener('bm:visitor-branch-changed', event => {
                    if (reportType !== 'visitor_followup' || !branchAwareReporting) return;
                    const option = reportBranches.find(item => item.branch_id === event.detail?.branchId);
                    if (!option) return;
                    branchChanged(option);
                    if (branchSelect) branchSelect.value = option.branch_id;
                });

                el('visitor-report-generate').addEventListener('click', async () => {
                    const button = el('visitor-report-generate');
                    button.disabled = true;
                    try {
                        period = reportingWindow('visitor-report');
                        if (branchAwareReporting && !reportChurchId) {
                            throw new Error('No currently authorised branch is available for this report.');
                        }
                        const rpcName = reportType === 'visitor_followup'
                            ? 'get_church_visitor_report' : 'get_my_visitor_followup_report';
                        const args = branchAwareReporting
                            ? { p_church_id: reportChurchId, p_from: period.fromIso, p_to: period.toIso }
                            : { p_from: period.fromIso, p_to: period.toIso };
                        const { data, error } = await client.rpc(rpcName, args);
                        if (error) throw error;
                        latest = Array.isArray(data) ? data[0] : data;
                        if (!latest) throw new Error('The visitor report returned no result.');
                        definitions = metricDefinitions(reportType);
                        renderMetrics(el('visitor-report-metrics'), definitions, latest);
                        el('visitor-report-export').disabled = false;
                        setFeedback('visitor-report-feedback',
                            'Report ready for ' + period.from + ' to ' + period.to + ' (' + period.timeZone + ').');
                    } catch (error) {
                        latest = null;
                        el('visitor-report-export').disabled = true;
                        setFeedback('visitor-report-feedback', error?.message || 'Could not generate visitor report.', true);
                    } finally { button.disabled = false; }
                });

                el('visitor-report-export').addEventListener('click', async () => {
                    if (!latest || !period) return;
                    const button = el('visitor-report-export');
                    button.disabled = true;
                    try {
                        const exportArgs = {
                            ...(branchAwareReporting ? { p_church_id: reportChurchId } : {}),
                            p_report_type: reportType,
                            p_from: period.fromIso,
                            p_to: period.toIso,
                            p_row_count: definitions.length
                        };
                        const { error } = await client.rpc('record_visitor_report_export', exportArgs);
                        if (error) throw error;
                        saveBlob(createCsvBlob(title, reportChurchName, period, definitions, latest),
                            'believersmeet-' + reportType.replace(/_/g, '-') + '-' +
                            period.from + '-to-' + period.to + '.csv');
                        setFeedback('visitor-report-feedback',
                            'Aggregate CSV downloaded. The export was recorded for the selected branch without storing visitor contact details.');
                    } catch (error) {
                        setFeedback('visitor-report-feedback', error?.message || 'The export could not be audited; no file was downloaded.', true);
                    } finally { button.disabled = false; }
                });
            }
        }
    }

    document.addEventListener('DOMContentLoaded', init);
})();
