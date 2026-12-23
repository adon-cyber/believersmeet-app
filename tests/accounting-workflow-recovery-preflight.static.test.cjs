'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const readMigration = (name) => fs.readFileSync(
    path.join(__dirname, '..', 'supabase', 'migrations', name),
    'utf8'
);

const earlierTicketAccounting = readMigration(
    '20261129190000_event_ticket_deferred_revenue_accounting.sql'
);
const recoveredWorkflows = readMigration(
    '20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql'
);

test('later Accounting recovery may replace the event-ticket recognition helper created by Tranche 2C', () => {
    assert.match(
        earlierTicketAccounting,
        /CREATE FUNCTION public\\.accounting_event_ticket_try_recognize_order\\s*\\(p_transaction_id UUID\\)/i,
        'Tranche 2C must remain the earlier creator of the helper.'
    );

    const preflight = recoveredWorkflows.match(/DO \\$preflight\\$([\\s\\S]*?)\\$preflight\\$;/i);
    assert.ok(preflight, 'The workflow recovery preflight must remain present.');

    assert.doesNotMatch(
        preflight[1],
        /accounting_event_ticket_try_recognize_order/i,
        'The preflight must not reject the helper that an earlier ordered migration already created.'
    );

    assert.match(
        recoveredWorkflows,
        /CREATE OR REPLACE FUNCTION public\\.accounting_event_ticket_try_recognize_order\\s*\\(p_transaction_id uuid\\)/i,
        'The later recovery must explicitly replace the earlier helper.'
    );
});
