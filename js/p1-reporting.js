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
        if (/^[\\u0000-\\u0020\\uFEFF]*[=+\\-@]/.test(text)) {
            text = "'" + text;
        }
        return /[",\\r\\n]/.test(text) ? '"' + text.replace(/"/g, '""') + '"' : text;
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
        if (profileError || !profile || profile.status !== 'active' || profile.is_blocked === true || !profile.church_id) return;

        const churchId = profile.church_id;
        const { data: church } = await client.from('churches').select('name').eq('id', churchId).maybeSingle();
        const churchName = church?.name || 'Your church';

        if (attendanceSurface) {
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
            visitorSurface.classList.remove('hidden');
            const reportType = profile.role === 'church_admin' ? 'visitor_followup' : 'my_visitor_followup';
            const title = reportType === 'visitor_followup' ? 'Church visitor & follow-up report' : 'My follow-up workload report';
            el('visitor-report-heading').textContent = title;
            el('visitor-report-description').textContent = reportType === 'visitor_followup'
                ? 'Church-wide aggregate totals only. This view never downloads visitor names, phone numbers, email addresses or notes.'
                : 'Your own assigned follow-up workload only. Other workers’ visitor assignments and activity are not included.';
            el('visitor-report-export').textContent = 'Download aggregate CSV';
            el('visitor-report-from').value = localDateString(new Date(Date.now() - 29 * 86400000));
            el('visitor-report-to').value = localDateString();
            let latest = null;
            let period = null;
            let definitions = metricDefinitions(reportType);

            el('visitor-report-generate').addEventListener('click', async () => {
                const button = el('visitor-report-generate');
                button.disabled = true;
                try {
                    period = reportingWindow('visitor-report');
                    const rpcName = reportType === 'visitor_followup'
                        ? 'get_church_visitor_report' : 'get_my_visitor_followup_report';
                    const { data, error } = await client.rpc(rpcName, {
                        p_from: period.fromIso,
                        p_to: period.toIso
                    });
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
                    const { error } = await client.rpc('record_visitor_report_export', {
                        p_report_type: reportType,
                        p_from: period.fromIso,
                        p_to: period.toIso,
                        p_row_count: definitions.length
                    });
                    if (error) throw error;
                    saveBlob(createCsvBlob(title, churchName, period, definitions, latest),
                        'believersmeet-' + reportType.replace(/_/g, '-') + '-' + period.from + '-to-' + period.to + '.csv');
                    setFeedback('visitor-report-feedback', 'Aggregate CSV downloaded. The export was recorded without storing visitor contact details.');
                } catch (error) {
                    setFeedback('visitor-report-feedback', error?.message || 'The export could not be audited; no file was downloaded.', true);
                } finally { button.disabled = false; }
            });
        }
    }

    document.addEventListener('DOMContentLoaded', init);
})();
