/*
 * BelieversMeet Accounting - Reconciliation CSV intake validation.
 * Pure parser/validator: no DOM, Supabase, storage, or network access.
 */
(() => {
    'use strict';

    const MAX_CSV_FILE_BYTES = 5 * 1024 * 1024;
    const MAX_STATEMENT_LINES = 5000;
    const MAX_CASH_DENOMINATIONS = 100;
    const MAX_LINE_NUMBER = 2147483647;

    function validateCsvFile(file) {
        if (!file || typeof file !== 'object') throw new Error('Choose a CSV file to import.');
        const name = String(file.name || '').trim();
        if (!name || !name.toLowerCase().endsWith('.csv')) {
            throw new Error('Choose a file with the .csv extension.');
        }
        const size = Number(file.size);
        if (!Number.isFinite(size) || size <= 0) throw new Error('The selected CSV file is empty or unreadable.');
        if (size > MAX_CSV_FILE_BYTES) {
            throw new Error('CSV files are limited to 5 MB. Split this statement into smaller date ranges and import them in order.');
        }
        return true;
    }

    function pushNonEmptyRow(rows, row) {
        if (row.some((value) => String(value).trim() !== '')) rows.push(row);
    }

    function parseCsv(text) {
        const input = String(text ?? '').replace(/^\uFEFF/, '');
        const rows = [];
        let row = [];
        let field = '';
        let quoted = false;
        let closedQuote = false;

        for (let index = 0; index < input.length; index += 1) {
            const character = input[index];

            if (quoted) {
                if (character === '"' && input[index + 1] === '"') {
                    field += '"';
                    index += 1;
                } else if (character === '"') {
                    quoted = false;
                    closedQuote = true;
                } else {
                    field += character;
                }
                continue;
            }

            if (character === '"') {
                if (field.trim() !== '' || closedQuote) {
                    throw new Error('The CSV file contains a quote in an unquoted field.');
                }
                field = '';
                quoted = true;
                continue;
            }

            if (character === ',') {
                row.push(field);
                field = '';
                closedQuote = false;
                continue;
            }

            if (character === '\n' || character === '\r') {
                row.push(field);
                pushNonEmptyRow(rows, row);
                row = [];
                field = '';
                closedQuote = false;
                if (character === '\r' && input[index + 1] === '\n') index += 1;
                continue;
            }

            if (closedQuote) {
                if (character === ' ' || character === '\t') continue;
                throw new Error('The CSV file contains characters after a closing quote.');
            }

            field += character;
        }

        if (quoted) throw new Error('The CSV file contains an unterminated quoted field.');
        if (field.length || row.length || closedQuote) {
            row.push(field);
            pushNonEmptyRow(rows, row);
        }
        return rows;
    }

    function normalizeCsvNumber(value, label, allowNegative = false) {
        const normalized = String(value ?? '').trim();
        const pattern = allowNegative
            ? /^[-+]?(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$/
            : /^(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d+)?$/;
        if (!pattern.test(normalized)) {
            throw new Error(label + ' must be a valid number with correctly grouped thousands separators.');
        }
        return normalized.replace(/,/g, '');
    }

    function validateIsoDate(value, label) {
        const normalized = String(value ?? '').trim();
        const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(normalized);
        if (!match) throw new Error(label + ' must use YYYY-MM-DD.');
        const year = Number(match[1]);
        const month = Number(match[2]);
        const day = Number(match[3]);
        if (year < 1 || month < 1 || month > 12 || day < 1 || day > 31) {
            throw new Error(label + ' must be a real calendar date.');
        }
        const date = new Date(0);
        date.setUTCHours(0, 0, 0, 0);
        date.setUTCFullYear(year, month - 1, day);
        if (date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) {
            throw new Error(label + ' must be a real calendar date.');
        }
        return normalized;
    }

    function parseStatementCsv(text, currency, parseCurrencyAmount, parseSignedCurrencyAmount) {
        if (typeof parseCurrencyAmount !== 'function') {
            throw new Error('Native-currency precision validation is unavailable.');
        }
        const input = String(text ?? '');
        if (typeof TextEncoder !== 'undefined'
            && new TextEncoder().encode(input).byteLength > MAX_CSV_FILE_BYTES) {
            throw new Error('CSV files are limited to 5 MB. Split this statement into smaller date ranges and import them in order.');
        }

        const rows = parseCsv(input);
        if (rows.length < 1) throw new Error('The CSV file is empty.');
        const headers = rows[0].map((value) => String(value).trim().toLowerCase());
        if (headers.some((name) => !name)) throw new Error('The CSV header contains an empty column name.');
        if (new Set(headers).size !== headers.length) throw new Error('The CSV header contains duplicate column names.');
        const required = ['transaction_date', 'direction', 'description', 'amount'];
        const missing = required.filter((name) => !headers.includes(name));
        if (missing.length) throw new Error('CSV is missing required column(s): ' + missing.join(', ') + '.');
        const dataRowCount = rows.length - 1;
        if (dataRowCount > MAX_STATEMENT_LINES) {
            throw new Error('A statement can contain at most ' + MAX_STATEMENT_LINES.toLocaleString() + ' transaction lines.');
        }

        const get = (row, name) => {
            const index = headers.indexOf(name);
            return index < 0 ? '' : String(row[index] ?? '').trim();
        };
        const lines = [];
        const seenLineNumbers = new Set();
        const seenSourceKeys = new Set();
        const directionMap = {
            credit: 'credit', cr: 'credit', deposit: 'credit', deposit_in: 'credit', inflow: 'credit',
            debit: 'debit', dr: 'debit', withdrawal: 'debit', withdraw: 'debit', outflow: 'debit'
        };

        for (let index = 1; index < rows.length; index += 1) {
            const row = rows[index];
            if (row.length !== headers.length) {
                throw new Error('CSV row ' + (index + 1) + ': expected ' + headers.length + ' columns but found ' + row.length + '.');
            }

            const date = validateIsoDate(get(row, 'transaction_date'), 'CSV row ' + (index + 1) + ' transaction_date');
            const valueDateRaw = get(row, 'value_date');
            const valueDate = valueDateRaw
                ? validateIsoDate(valueDateRaw, 'CSV row ' + (index + 1) + ' value_date')
                : null;
            const directionRaw = get(row, 'direction').toLowerCase();
            const direction = directionMap[directionRaw];
            if (!direction) {
                throw new Error('CSV row ' + (index + 1) + ': direction must be credit/debit (or a supported deposit/withdrawal label).');
            }

            const openingRaw = get(row, 'is_opening_balance').toLowerCase();
            if (openingRaw && !['true', '1', 'yes', 'false', '0', 'no'].includes(openingRaw)) {
                throw new Error('CSV row ' + (index + 1) + ': is_opening_balance must be true/false, yes/no or 1/0.');
            }
            const isOpening = ['true', '1', 'yes'].includes(openingRaw);
            const lineNumberRaw = get(row, 'line_number');
            const lineNumber = lineNumberRaw ? Number(lineNumberRaw) : index;
            if (!Number.isSafeInteger(lineNumber) || lineNumber < 1 || lineNumber > MAX_LINE_NUMBER) {
                throw new Error('CSV row ' + (index + 1) + ': line_number must be a positive whole number.');
            }
            if (seenLineNumbers.has(lineNumber)) {
                throw new Error('CSV row ' + (index + 1) + ': line_number ' + lineNumber + ' is duplicated.');
            }
            seenLineNumbers.add(lineNumber);

            const description = get(row, 'description');
            if (!description || description.length > 500) {
                throw new Error('CSV row ' + (index + 1) + ': description must contain between 1 and 500 characters.');
            }
            const reference = get(row, 'reference') || null;
            if (reference && reference.length > 160) {
                throw new Error('CSV row ' + (index + 1) + ': reference cannot exceed 160 characters.');
            }
            const amountText = normalizeCsvNumber(get(row, 'amount'), 'CSV row ' + (index + 1) + ' amount');
            const amount = parseCurrencyAmount(amountText, 'CSV row ' + (index + 1) + ' amount', currency, false);
            if (!Number.isFinite(amount) || amount <= 0) {
                throw new Error('CSV row ' + (index + 1) + ': amount must be a positive finite value.');
            }

            const runningRaw = get(row, 'running_balance');
            if (runningRaw && typeof parseSignedCurrencyAmount !== 'function') {
                throw new Error('Signed native-currency balance validation is unavailable.');
            }
            const runningBalance = runningRaw
                ? parseSignedCurrencyAmount(
                    normalizeCsvNumber(runningRaw, 'CSV row ' + (index + 1) + ' running_balance', true),
                    'CSV row ' + (index + 1) + ' running_balance', currency, true
                )
                : null;
            if (runningBalance !== null && !Number.isFinite(runningBalance)) {
                throw new Error('CSV row ' + (index + 1) + ': running_balance must be finite.');
            }

            const sourceLineKey = get(row, 'source_line_key') || null;
            if (sourceLineKey && sourceLineKey.length > 160) {
                throw new Error('CSV row ' + (index + 1) + ': source_line_key cannot exceed 160 characters.');
            }
            if (sourceLineKey && seenSourceKeys.has(sourceLineKey)) {
                throw new Error('CSV row ' + (index + 1) + ': source_line_key is duplicated.');
            }
            if (sourceLineKey) seenSourceKeys.add(sourceLineKey);

            lines.push({
                line_number: lineNumber,
                transaction_date: date,
                value_date: valueDate,
                direction,
                description,
                reference,
                amount,
                running_balance: runningBalance,
                source_line_key: sourceLineKey,
                is_opening_balance: isOpening
            });
        }

        // Header-only CSV is intentionally valid: zero-activity periods are supported.
        return lines;
    }

    const api = Object.freeze({
        MAX_CSV_FILE_BYTES,
        MAX_STATEMENT_LINES,
        MAX_CASH_DENOMINATIONS,
        validateCsvFile,
        parseCsv,
        parseStatementCsv
    });

    const root = typeof window !== 'undefined' ? window : globalThis;
    root.BelieversMeetReconciliationCsv = api;
})();
