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
const tranche3A = readMigration(
    '20261130100000_event_ticket_multicurrency_foundation.sql'
);
const recoveredWorkflows = readMigration(
    '20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql'
);

test('later Accounting recovery may replace the event-ticket recognition helper created by Tranche 2C', () => {
    assert.match(
        earlierTicketAccounting,
        /CREATE FUNCTION public\.accounting_event_ticket_try_recognize_order\s*\(p_transaction_id UUID\)/i,
        'Tranche 2C must remain the earlier creator of the helper.'
    );

    const preflight = recoveredWorkflows.match(/DO \$preflight\$([\s\S]*?)\$preflight\$;/i);
    assert.ok(preflight, 'The workflow recovery preflight must remain present.');

    assert.doesNotMatch(
        preflight[1],
        /accounting_event_ticket_try_recognize_order/i,
        'The preflight must not reject the helper that an earlier ordered migration already created.'
    );

    assert.match(
        recoveredWorkflows,
        /CREATE OR REPLACE FUNCTION public\.accounting_event_ticket_try_recognize_order\s*\(p_transaction_id uuid\)/i,
        'The later recovery must explicitly replace the earlier helper.'
    );
});

test('Tranche 3A owns source-event precision and the later workflow recovery reuses it', () => {
    assert.match(
        tranche3A,
        /ADD COLUMN IF NOT EXISTS source_currency_minor_unit_exponent smallint/i,
        'Tranche 3A must add the source-event precision snapshot.'
    );
    assert.match(
        tranche3A,
        /ADD CONSTRAINT accounting_source_events_source_precision_chk/i,
        'Tranche 3A must own the source-event precision constraint.'
    );
    assert.match(
        tranche3A,
        /ADD CONSTRAINT accounting_source_events_source_currency_catalog_fk/i,
        'Tranche 3A must own the ISO currency catalogue foreign key.'
    );
    assert.match(
        tranche3A,
        /CREATE TRIGGER accounting_source_events_currency_precision_guard_trg/i,
        'Tranche 3A must own the immutable source-event precision trigger.'
    );

    const preflight = recoveredWorkflows.match(/DO \$preflight\$([\s\S]*?)\$preflight\$;/i);
    assert.ok(preflight, 'The workflow recovery preflight must remain present.');
    assert.match(
        preflight[1],
        /accounting_source_events_currency_precision_guard_trg/i,
        'The later migration must require the Tranche 3A trigger.'
    );
    assert.match(
        preflight[1],
        /accounting_source_event_currency_precision_guard\(\)/i,
        'The later migration must require the Tranche 3A precision function.'
    );
    assert.match(
        preflight[1],
        /source_currency_minor_unit_exponent/i,
        'The later migration must require the existing precision column.'
    );

    assert.doesNotMatch(
        recoveredWorkflows,
        /ADD COLUMN(?: IF NOT EXISTS)? source_currency_minor_unit_exponent/i,
        'The later migration must not add a duplicate source-event precision column.'
    );
    assert.doesNotMatch(
        recoveredWorkflows,
        /ADD CONSTRAINT accounting_source_events_source_currency_catalog_fk/i,
        'The later migration must not recreate the Tranche 3A currency catalogue foreign key.'
    );
    assert.doesNotMatch(
        recoveredWorkflows,
        /CREATE TRIGGER accounting_source_events_currency_precision_guard_trg/i,
        'The later migration must not create a duplicate Tranche 3A trigger.'
    );
    assert.doesNotMatch(
        recoveredWorkflows,
        /CREATE OR REPLACE FUNCTION public\.accounting_source_event_currency_precision_guard/i,
        'The later migration must reuse the Tranche 3A precision function.'
    );

    assert.match(
        earlierTicketAccounting,
        /ADD CONSTRAINT accounting_source_events_event_ticket_chk/i,
        'Tranche 2C must own the expanded event-type constraint.'
    );
    for (const eventType of [
        'payment_completed',
        'payment_reversed',
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized'
    ]) {
        assert.ok(
            earlierTicketAccounting.includes("'" + eventType + "'"),
            'Tranche 2C must include the event type ' + eventType
        );
    }

    assert.match(
        preflight[1],
        /accounting_source_events_event_ticket_chk/i,
        'The later migration must require the existing Tranche 2C event-type constraint.'
    );
    assert.match(
        preflight[1],
        /pg_get_constraintdef/i,
        'The later migration must verify the existing event-type constraint definition.'
    );
    assert.doesNotMatch(
        recoveredWorkflows,
        /DROP CONSTRAINT accounting_source_events_event_chk/i,
        'The later migration must not drop the obsolete pre-Tranche 2C constraint name.'
    );
    assert.doesNotMatch(
        recoveredWorkflows,
        /ADD CONSTRAINT accounting_source_events_event_ticket_chk/i,
        'The later migration must not recreate the Tranche 2C event-type constraint.'
    );
});
