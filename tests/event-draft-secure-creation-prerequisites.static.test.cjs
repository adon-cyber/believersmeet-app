'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const migration = read('supabase/migrations/20261222091102_event_drafts_workflow.sql');
const legacyCreation = read('supabase/migrations/20261128150000_secure_event_creation_rpc.sql');
const postgresSupplement = read('tests/event-drafts-postgres-supplement.sql');

const contentGateStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.can_manage_church_content');
const creationGateStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.can_create_event');
const pricedRpcStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.create_event_secure');
const preflightStart = migration.indexOf('DO $preflight$');

test('event authorization and priced creation prerequisites exist before Event Draft preflight', () => {
    assert.ok(contentGateStart >= 0);
    assert.ok(creationGateStart > contentGateStart);
    assert.ok(pricedRpcStart > creationGateStart);
    assert.ok(preflightStart > pricedRpcStart);
    assert.match(migration, /to_regprocedure\('public\.can_manage_church_content\(uuid\)'\) IS NULL/);
    assert.match(migration, /to_regprocedure\('public\.can_create_event\(uuid,uuid,uuid,uuid\)'\) IS NULL/);
    assert.match(migration, /to_regprocedure\('public\.create_event_secure\(text,text,timestamp with time zone,text,text,text,text,text,numeric,text\)'\) IS NULL/);
});

test('church content authorization requires an approved, active, unblocked church admin or platform admin', () => {
    const helper = migration.slice(contentGateStart, creationGateStart);
    assert.match(helper, /RETURNS boolean[\s\S]*?LANGUAGE sql[\s\S]*?STABLE[\s\S]*?SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.ok(helper.includes('public.is_super_admin()'));
    assert.ok(helper.includes("p.role = 'church_admin'"));
    assert.ok(helper.includes("p.status = 'active'"));
    assert.ok(helper.includes('p.is_blocked IS FALSE'));
    assert.ok(helper.includes('c.status = \'approved\''));
    assert.ok(helper.includes('p.church_id = p_church_id'));
    assert.ok(helper.includes('private.church_has_subscription_entitlement'));
    assert.ok(helper.includes('ALTER FUNCTION public.can_manage_church_content(uuid) OWNER TO postgres'));
    assert.ok(helper.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.ok(helper.includes('GRANT EXECUTE ON FUNCTION public.can_manage_church_content(uuid)'));
});

test('event creation authorization enforces same-church identity and separated admin roles', () => {
    const helper = migration.slice(creationGateStart, pricedRpcStart);
    assert.match(helper, /RETURNS boolean[\s\S]*?LANGUAGE sql[\s\S]*?STABLE[\s\S]*?SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    for (const required of [
        'public.is_super_admin()',
        "actor.role IN ('admin', 'church_admin')",
        "actor.status = 'active'",
        'COALESCE(actor.is_blocked, false) = false',
        'p_church_id = actor.church_id',
        'p_host_church_id = actor.church_id',
        'p_created_by = auth.uid()',
        'p_user_id = auth.uid()',
        'actor.is_approved IS TRUE',
        'public.can_manage_church_content(p_church_id)'
    ]) assert.ok(helper.includes(required), 'missing event authorization condition: ' + required);
    assert.ok(helper.includes('ALTER FUNCTION public.can_create_event(uuid,uuid,uuid,uuid) OWNER TO postgres'));
    assert.ok(helper.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.ok(helper.includes('GRANT EXECUTE ON FUNCTION public.can_create_event(uuid,uuid,uuid,uuid)'));
});

test('priced event RPC validates supported currency precision and pricing semantics before insert', () => {
    const rpc = migration.slice(pricedRpcStart, preflightStart);
    assert.match(rpc, /CREATE OR REPLACE FUNCTION public\.create_event_secure\([\s\S]*?p_pricing_type text,[\s\S]*?p_ticket_price numeric,[\s\S]*?p_currency_code text/);
    assert.match(rpc, /RETURNS uuid[\s\S]*?LANGUAGE plpgsql[\s\S]*?SECURITY DEFINER[\s\S]*?SET search_path TO ''/);
    assert.ok(rpc.includes('public.can_create_event(v_church_id, NULL, v_actor_id, v_profile_id)'));
    assert.ok(rpc.includes('public.accounting_church_currencies'));
    assert.ok(rpc.includes('public.accounting_currency_catalog'));
    assert.ok(rpc.includes('enabled.is_enabled IS TRUE'));
    assert.ok(rpc.includes('c.is_platform_supported IS TRUE'));
    assert.ok(rpc.includes('c.minor_unit_exponent BETWEEN 0 AND 6'));
    assert.ok(rpc.includes('pg_catalog.round(p_ticket_price, v_minor_unit_exponent::integer)'));
    assert.ok(rpc.includes("v_pricing_type = 'free' AND p_ticket_price <> 0"));
    assert.ok(rpc.includes("v_pricing_type = 'paid' AND p_ticket_price <= 0"));
    assert.ok(rpc.includes('pricing_type, ticket_price, currency_code'));
    assert.ok(rpc.includes('ALTER FUNCTION public.create_event_secure('));
    assert.ok(rpc.includes('FROM PUBLIC, anon, authenticated, service_role'));
    assert.ok(rpc.includes('TO authenticated'));
});

test('disposable PostgreSQL supplement uses real event-creation functions from the migration', () => {
    assert.ok(postgresSupplement.includes('ALTER TABLE public.profiles'));
    assert.ok(postgresSupplement.includes("ADD COLUMN role text NOT NULL DEFAULT 'church_admin'"));
    assert.ok(postgresSupplement.includes('ADD COLUMN is_approved boolean NOT NULL DEFAULT true'));
    assert.ok(postgresSupplement.includes('ALTER COLUMN id SET DEFAULT gen_random_uuid()'));
    for (const column of [
        'ADD COLUMN description text',
        'ADD COLUMN location text',
        'ADD COLUMN created_by uuid',
        'ADD COLUMN category text',
        'ADD COLUMN image_url text',
        'ADD COLUMN invited_church_ids uuid[]',
        'ADD COLUMN coupon_color text',
        'ADD COLUMN user_id uuid'
    ]) assert.ok(postgresSupplement.includes(column), 'missing event fixture column: ' + column);
    assert.ok(postgresSupplement.includes('CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement('));
    assert.ok(postgresSupplement.includes('SET search_path TO \'\''));
    assert.ok(!postgresSupplement.includes('CREATE OR REPLACE FUNCTION public.can_create_event'));
    assert.ok(!postgresSupplement.includes('CREATE OR REPLACE FUNCTION public.create_event_secure'));
});

test('the prior seven-argument secure event RPC overload remains present', () => {
    assert.match(legacyCreation, /CREATE OR REPLACE FUNCTION public\.create_event_secure\([\s\S]*?p_coupon_color text DEFAULT '[^']+'[\s\S]*?p_image_url text DEFAULT NULL/);
    assert.match(legacyCreation, /REVOKE ALL ON FUNCTION public\.create_event_secure\([\s\S]*?FROM PUBLIC, anon, authenticated/);
});
