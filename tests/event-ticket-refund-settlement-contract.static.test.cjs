const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

const migration = read('supabase/migrations/20261224180000_event_ticket_refund_ledger.sql');
const runtime = read('tests/event-ticket-refund-ledger-postgres-contract.sql');
const evidenceApi = read('lib/event-ticket-refund-evidence-api.js');
const evidenceRouter = read('api/pesapal-event-ticket-capabilities.js');
const vercelConfig = JSON.parse(read('vercel.json'));
const evidenceLibrary = read('lib/event-ticket-refund-evidence.js');
const integrationAudit = read('docs/EVENT_TICKET_REFUND_ACCOUNTING_ATTENDEE_CAPACITY_INTEGRATION_AUDIT_20261224.md');
const finalizationContract = read('docs/EVENT_TICKET_REFUND_SETTLEMENT_FINALIZATION_CONTRACT_20261224.md');

test('settlement evidence is bound to an approved and provider-accepted or reviewed refund', () => {
    assert.match(migration, /CREATE TABLE private\.event_ticket_refund_settlement_evidence/);
    assert.match(migration, /v_request\.request_status NOT IN \('provider_accepted','requires_review'\)/);
    assert.match(migration, /v_request\.requested_amount IS DISTINCT FROM p_settlement_amount/);
    assert.match(migration, /v_request\.currency_code IS DISTINCT FROM v_currency/);
    assert.match(migration, /evidence_sha256 ~ '\^\[0-9a-f\]\{64\}\$'/);
    assert.match(migration, /storage_object_key ~ \([\s\S]*?\[\.\]\(pdf\|jpg\|png\)/);
});

test('evidence and verification use separate authenticated actors and distinct permissions', () => {
    const recorder = migration.slice(
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_record_settlement_evidence('),
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_verify_settlement_evidence(')
    );
    const verifier = migration.slice(
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_verify_settlement_evidence('),
        migration.indexOf('COMMENT ON TABLE private.event_ticket_refund_requests')
    );
    assert.match(recorder, /v_actor UUID := auth\.uid\(\)/);
    assert.match(recorder, /accounting\.event_ticket_refunds\.evidence\.record/);
    assert.match(recorder, /v_actor = v_request\.requested_by_user_id/);
    assert.match(recorder, /v_actor IS NOT DISTINCT FROM v_request\.approver_user_id/);
    assert.match(verifier, /v_actor UUID := auth\.uid\(\)/);
    assert.match(verifier, /accounting\.event_ticket_refunds\.evidence\.verify/);
    assert.match(verifier, /v_actor IS NOT DISTINCT FROM v_evidence\.recorded_by_user_id/);

    const recorderTransactionLock = recorder.indexOf('FROM public.transactions t');
    const recorderOrderLock = recorder.indexOf('FROM public.event_ticket_orders o');
    const recorderChurchLock = recorder.indexOf('pg_advisory_xact_lock');
    const verifierTransactionLock = verifier.indexOf('FROM public.transactions t');
    const verifierOrderLock = verifier.indexOf('FROM public.event_ticket_orders o');
    const verifierChurchLock = verifier.indexOf('pg_advisory_xact_lock');

    assert.ok(recorderTransactionLock >= 0 && recorderTransactionLock < recorderOrderLock);
    assert.ok(recorderOrderLock < recorderChurchLock);
    assert.ok(verifierTransactionLock >= 0 && verifierTransactionLock < verifierOrderLock);
    assert.ok(verifierOrderLock < verifierChurchLock);
    assert.match(migration, /CREATE TABLE private\.event_ticket_refund_settlement_verifications/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_evidence/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_verifications/);
});

test('only the trusted server can attest file hashes and each attestation can be consumed once', () => {
    const attestor = migration.slice(
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_attest_settlement_evidence_file('),
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata(')
    );
    const metadata = migration.slice(
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata('),
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_record_settlement_evidence(')
    );
    assert.match(attestor, /current_setting\('request\.jwt\.claim\.role'/);
    assert.match(attestor, /v_role IS DISTINCT FROM 'service_role'/);
    assert.match(attestor, /active member of an approved church/i);
    assert.match(attestor, /INSERT INTO private\.event_ticket_refund_settlement_evidence_attestations/);
    assert.match(metadata, /accounting\.event_ticket_refunds\.evidence\.verify/);
    assert.match(metadata, /storage_object_key/);
    assert.match(migration, /UNIQUE \(attestation_id\)/);
    assert.match(migration, /event_ticket_refund_attestation_uses/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_evidence_attestations/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_attestation_uses/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_refund_attest_settlement_evidence_file[\s\S]*?TO service_role/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_refund_get_settlement_evidence_storage_metadata[\s\S]*?TO authenticated/);
});

test('Preview API stores private evidence, downloads it again and hashes the retained bytes', () => {
    assert.match(evidenceApi, /VERCEL_ENV[\s\S]{0,120}preview/);
    assert.match(evidenceApi, /EVENT_TICKET_EVIDENCE_STORAGE_ENABLED/);
    assert.match(evidenceRouter, /bodyParser:\s*false/);
    assert.match(evidenceRouter, /__mode/);
    assert.match(evidenceRouter, /refundEvidenceHandler\(req, res\)/);
    assert.ok(vercelConfig.rewrites.some(rule => rule.source === '/api/event-ticket-refund-evidence' && rule.destination === '/api/pesapal-event-ticket-capabilities?__mode=refund-evidence'));
    assert.match(evidenceApi, /createBucket\(EVIDENCE_BUCKET_ID,[\s\S]*?public:\s*false/);
    assert.match(evidenceApi, /upsert:\s*false/);
    assert.match(evidenceApi, /\.download\(objectKey\)/);
    assert.match(evidenceApi, /inspectEvidenceBytes\(Buffer\.from\(await data\.arrayBuffer\(\)\)\)/);
    assert.match(evidenceApi, /p_evidence_sha256:\s*input\.sha256/);
    assert.match(evidenceApi, /p_upload_attestation_id:\s*attestationId/);
    assert.match(evidenceApi, /event_ticket_refund_get_settlement_evidence_storage_metadata/);
    assert.match(evidenceApi, /event_ticket_refund_verify_settlement_evidence/);
    assert.doesNotMatch(evidenceApi, /createSignedUrl|getPublicUrl|createSignedUploadUrl/);
    assert.doesNotMatch(evidenceApi, /p_evidence_sha256:\s*req\./);
    assert.match(evidenceLibrary, /createHash\('sha256'\)/);
    assert.match(evidenceLibrary, /MAX_EVIDENCE_FILE_BYTES = 4 \* 1024 \* 1024/);
    assert.match(evidenceLibrary, /application\/pdf/);
});

test('PostgreSQL contract exercises server attestations, one-use consumption and non-finalization', () => {
    assert.match(runtime, /active authorized same-church evidence recorder passes upload preflight/);
    assert.match(runtime, /active same-church user without evidence permission is rejected before file upload/);
    assert.match(runtime, /refund requester is rejected before evidence file upload/);
    assert.match(runtime, /authenticated user cannot create a trusted storage hash attestation/);
    assert.match(runtime, /server attestation rejects an invalid SHA-256 digest/);
    assert.match(runtime, /authorized recorder consumes a one-use server hash attestation/);
    assert.match(runtime, /recording attestation can be consumed only once/);
    assert.match(runtime, /second active same-church actor independently verifies using a fresh server hash attestation/);
    assert.match(runtime, /a consumed verification attestation cannot be reused/);
    assert.match(runtime, /settlement amount must exactly match approved request/);
    assert.match(runtime, /settlement currency must exactly match approved request/);
    assert.match(runtime, /active same-church user without evidence permission cannot record evidence/);
    assert.match(runtime, /active same-church user without verification permission cannot verify evidence/);
    assert.match(runtime, /inactive profile with a mapped evidence permission is rejected/);
    assert.match(runtime, /blocked profile with a mapped evidence permission is rejected/);
    assert.match(runtime, /active user from another church cannot record settlement evidence/);
    assert.match(runtime, /active user from another church cannot verify settlement evidence/);
    assert.match(runtime, /recording evidence alone does not verify or finalize refund/);
    assert.match(runtime, /independent evidence verification still does not finalize refund/);
});

test('all evidence security tables are private and direct API-role table grants remain denied', () => {
    const rlsBlock = migration.slice(migration.indexOf('DO $rls$'), migration.indexOf('$rls$;'));
    const postflight = migration.slice(migration.indexOf('DO $postflight$'), migration.indexOf('$postflight$;'));
    for (const table of [
        'event_ticket_refund_settlement_evidence',
        'event_ticket_refund_settlement_verifications',
        'event_ticket_refund_settlement_evidence_attestations',
        'event_ticket_refund_attestation_uses'
    ]) {
        assert.ok(rlsBlock.includes("'" + table + "'"), 'RLS setup includes ' + table);
        assert.ok(postflight.includes("'" + table + "'"), 'postflight checks ' + table);
        assert.ok(runtime.includes("'" + table + "'"), 'runtime contract checks ' + table);
    }
    assert.ok(rlsBlock.includes("'ALTER TABLE private.%I ENABLE ROW LEVEL SECURITY'"));
    assert.ok(rlsBlock.includes("'ALTER TABLE private.%I FORCE ROW LEVEL SECURITY'"));
    for (const signature of [
        'public.event_ticket_refund_attest_settlement_evidence_file',
        'public.event_ticket_refund_get_settlement_evidence_storage_metadata',
        'public.event_ticket_refund_assert_settlement_evidence_record_permission',
        'public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)',
        'public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)'
    ]) {
        assert.ok(runtime.includes(signature), 'runtime contract includes ' + signature);
    }
});

test('current refund-ledger tranche does not finalize refunds or mutate ticket/accounting/capacity records', () => {
    assert.doesNotMatch(
        migration,
        /UPDATE\s+public\.(?:transactions|event_ticket_orders|event_registrations|event_attendees)\b/i
    );
    assert.doesNotMatch(
        migration,
        /INSERT\s+INTO\s+public\.(?:accounting_source_events|accounting_journals|accounting_journal_lines)\b/i
    );
    assert.doesNotMatch(
        migration,
        /CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.event_ticket_refund_(?:finalize|confirm_settlement|record_settlement)\s*\(/i
    );
});

test('finalization contract retains the outstanding accounting, attendee and capacity gates', () => {
    assert.match(finalizationContract, /distinct refund-settlement source event and journal source type/i);
    assert.match(finalizationContract, /original transaction status COMPLETED/i);
    assert.match(finalizationContract, /preserve all existing check-in rows/i);
    assert.match(finalizationContract, /same event-scoped advisory lock/i);
    assert.match(finalizationContract, /already checked-in ticket is eligible for refund remains unapproved/i);
    assert.match(finalizationContract, /active, unblocked membership/i);
    assert.match(integrationAudit, /check-in/i);
    assert.match(integrationAudit, /capacity advisory lock/i);
});
