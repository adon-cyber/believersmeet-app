(function (global) {
    'use strict';

    function formatDateOnly(value) {
        const match = String(value ?? '').slice(0, 10).match(/^([0-9]{4})-([0-9]{2})-([0-9]{2})$/);
        if (!match) return 'Date to be announced';

        const year = Number(match[1]);
        const month = Number(match[2]);
        const day = Number(match[3]);
        const date = new Date(Date.UTC(year, month - 1, day, 12));
        if (Number.isNaN(date.getTime())) return 'Date to be announced';

        return new Intl.DateTimeFormat(undefined, {
            weekday: 'short',
            month: 'short',
            day: 'numeric',
            year: 'numeric',
            timeZone: 'UTC'
        }).format(date);
    }

    function formatUtcDate(date) {
        return new Intl.DateTimeFormat(undefined, {
            weekday: 'short',
            month: 'short',
            day: 'numeric',
            year: 'numeric',
            timeZone: 'UTC'
        }).format(date);
    }

    function formatSchedule(slot) {
        const timeZone = typeof slot?.timezone_name === 'string'
            ? slot.timezone_name.trim()
            : '';

        if (!slot?.starts_at) {
            return {
                dateLabel: formatDateOnly(slot?.event_date),
                timeLabel: 'Time to be confirmed',
                timezoneLabel: timeZone
                    ? 'Church local time · ' + timeZone
                    : 'Church timezone not configured'
            };
        }

        const instant = new Date(slot.starts_at);
        if (Number.isNaN(instant.getTime())) {
            return {
                dateLabel: formatDateOnly(slot?.event_date),
                timeLabel: 'Time to be confirmed',
                timezoneLabel: 'Church timezone not configured'
            };
        }

        if (!timeZone) {
            return {
                dateLabel: formatUtcDate(instant),
                timeLabel: 'Church timezone not configured',
                timezoneLabel: 'Church timezone not configured'
            };
        }

        try {
            const dateLabel = new Intl.DateTimeFormat(undefined, {
                weekday: 'short',
                month: 'short',
                day: 'numeric',
                year: 'numeric',
                timeZone
            }).format(instant);
            const timeLabel = new Intl.DateTimeFormat(undefined, {
                hour: '2-digit',
                minute: '2-digit',
                timeZone
            }).format(instant);

            return {
                dateLabel,
                timeLabel,
                timezoneLabel: 'Church local time · ' + timeZone
            };
        } catch (error) {
            return {
                dateLabel: formatUtcDate(instant),
                timeLabel: 'Church timezone not configured',
                timezoneLabel: 'Church timezone not configured'
            };
        }
    }

    global.BelieversMeetVolunteerTime = Object.freeze({ formatSchedule });
})(window);
