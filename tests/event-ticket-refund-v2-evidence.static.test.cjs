const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');
const migration = read('supabase/migrations/20261226180000_event_ticket_refund_v2_ledger.sql');
const runtime = read('tests/event-ticket-refund-v2-postgres-contract.sql');
const evidenceApi = read('lib/event-ticket-refund-evidence-api.js');
const evidenceRouter = read('api/pesapal-event-ticket-capabilities.js');
const vercelConfig = JSON.parse(read('vercel.json'));

test('settlement evidence is available only for provider-accepted or explicitly reviewed cases', () => {
  assert.match(migration, /CREATE TABLE private\.event_ticket_refund_settlement_evidence/);
  assert.match(migration, /v_request\.request_status NOT IN \('provider_accepted','requires_review'\)/);
  assert.match(migration, /v_request\.requested_amount IS DISTINCT FROM p_settlement_amount/);
  assert.match(migration, /v_request\.currency_code IS DISTINCT FROM v_currency/);
  assert.match(migration, /evidence_sha256 ~ '\^\[0-9a-f\]\{64\}\$'/);
  assert.match(migration, /storage_object_key ~ \([\s\S]*?\[\.\]\(pdf\|jpg\|png\)/);
});

test('recording and verification use separate authenticated actors and dedicated permissions', () => {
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
  assert.match(migration, /CREATE TABLE private\.event_ticket_refund_settlement_verifications/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_evidence/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_verifications/);
});

test('only the trusted server can attest stored file bytes and each attestation is one-use', () => {
  const attestor = migration.slice(
    migration.indexOf('CREATE FUNCTION public.event_ticket_refund_attest_settlement_evidence_file('),
    migration.indexOf('CREATE FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata(')
  );
  const metadata = migration.slice(
    migration.indexOf('CREATE FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata('),
    migration.indexOf('CREATE FUNCTION public.event_ticket_refund_assert_settlement_evidence_record_permission(')
  );
  assert.match(attestor, /current_setting\('request\.jwt\.claim\.role'/);
  assert.match(attestor, /v_role IS DISTINCT FROM 'service_role'/);
  assert.match(attestor, /INSERT INTO private\.event_ticket_refund_settlement_evidence_attestations/);
  assert.match(metadata, /accounting\.event_ticket_refunds\.evidence\.verify/);
  assert.match(metadata, /storage_object_key/);
  assert.match(migration, /UNIQUE \(attestation_id\)/);
  assert.match(migration, /event_ticket_refund_attestation_uses/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_evidence_attestations/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_attestation_uses/);
});

test('Preview evidence handler is behind the same refund gates and an independent storage flag', () => {
  assert.match(evidenceApi, /VERCEL_ENV[\s\S]{0,120}preview/);
  assert.match(evidenceApi, /isRefundSubmitEnabled\(process\.env\)/);
  assert.match(evidenceApi, /EVENT_TICKET_EVIDENCE_STORAGE_ENABLED/);
  assert.match(evidenceApi, /getSupabaseAdmin\(\)/);
  assert.match(evidenceApi, /getSupabaseUserContext\(accessToken\)/);
});

test('evidence uploads fail closed unless a private, bounded, allowlisted bucket was pre-provisioned', () => {
  assert.match(evidenceApi, /getBucket\(EVIDENCE_BUCKET_ID\)/);
  assert.match(evidenceApi, /bucket\.public !== false/);
  assert.match(evidenceApi, /MAX_EVIDENCE_FILE_BYTES/);
  assert.match(evidenceApi, /allowed_mime_types/);
  assert.match(evidenceApi, /EVIDENCE_BUCKET_UNAVAILABLE/);
  assert.match(evidenceApi, /EVIDENCE_BUCKET_MISCONFIGURED/);
  assert.doesNotMatch(evidenceApi, /createBucket\(/);
  assert.match(evidenceApi, /upsert:\s*false/);
  assert.match(evidenceApi, /\.download\(objectKey\)/);
  assert.match(evidenceApi, /inspectEvidenceBytes\(Buffer\.from\(await data\.arrayBuffer\(\)\)\)/);
  assert.doesNotMatch(evidenceApi, /createSignedUrl|getPublicUrl|createSignedUploadUrl/);
});

test('upload and independent verification use the exact V2 attestation RPCs', () => {
  assert.match(evidenceApi, /event_ticket_refund_assert_settlement_evidence_record_permission/);
  assert.match(evidenceApi, /event_ticket_refund_attest_settlement_evidence_file/);
  assert.match(evidenceApi, /event_ticket_refund_record_settlement_evidence/);
  assert.match(evidenceApi, /event_ticket_refund_get_settlement_evidence_storage_metadata/);
  assert.match(evidenceApi, /event_ticket_refund_verify_settlement_evidence/);
  assert.match(evidenceApi, /p_storage_object_key:\s*input\.objectKey/);
  assert.match(evidenceApi, /p_evidence_sha256:\s*input\.sha256/);
  assert.match(evidenceApi, /p_upload_attestation_id:\s*attestationId/);
  assert.match(evidenceApi, /p_hash_attestation_id:\s*attestationId/);
  assert.doesNotMatch(evidenceApi, /createSignedUrl|getPublicUrl|createSignedUploadUrl/);
});

test('public evidence path shares the existing function and disables Vercel body parsing for raw files', () => {
  assert.match(evidenceRouter, /bodyParser:\s*false/);
  assert.match(evidenceRouter, /req\.query\?\.__mode === 'refund-evidence'/);
  assert.match(evidenceRouter, /refundEvidenceHandler\(req, res\)/);
  assert.ok(vercelConfig.rewrites.some(rule =>
    rule.source === '/api/event-ticket-refund-evidence'
    && rule.destination === '/api/pesapal-event-ticket-capabilities?__mode=refund-evidence'
  ));
  assert.ok(vercelConfig.rewrites.some(rule =>
    rule.source === '/api/event-ticket-refund-submit'
    && rule.destination === '/api/pesapal-event-ticket-capabilities?__mode=refund-submit'
  ));
  const apiFiles = fs.readdirSync(path.join(__dirname, '..', 'api')).filter(name => name.endsWith('.js'));
  assert.equal(apiFiles.length, 12);
});

test('PostgreSQL contract keeps evidence and verification non-finalizing', () => {
  assert.match(runtime, /authorized recorder consumes a one-use server hash attestation/);
  assert.match(runtime, /second active same-church actor independently verifies using a fresh server hash attestation/);
  assert.match(runtime, /recording evidence alone does not verify or finalize refund/);
  assert.match(runtime, /independent evidence verification still does not finalize refund/);
  assert.doesNotMatch(migration, /UPDATE\s+public\.(?:transactions|event_ticket_orders|event_registrations|event_attendees)\b/i);
  assert.doesNotMatch(migration, /INSERT\s+INTO\s+public\.(?:accounting_source_events|accounting_journals|accounting_journal_lines)\b/i);
});
