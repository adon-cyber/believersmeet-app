'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const vm=require('node:vm');
const eventPage=fs.readFileSync(path.join(__dirname,'../events.html'),'utf8');
const migration=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261229280000_m2_branch_selected_event_creation_and_drafts.sql'),'utf8');

function body(name){
 const escaped=name.replaceAll('.','\\.');
 const found=migration.match(new RegExp('CREATE OR REPLACE FUNCTION\\s+'+escaped+'\\b[\\s\\S]*?AS \\$function\\$([\\s\\S]*?)\\$function\\$;','i'));
 assert.ok(found,'Missing branch-aware function '+name);
 return found[1];
}

test('Event creation uses the explicitly requested branch and preserves existing pricing validation',()=>{
 const create=body('public.create_event_for_branch_secure');
 assert.match(create,/p_church_id/);
 assert.match(create,/v_church_id := p_church_id/);
 assert.match(create,/public\.can_create_event\(v_church_id, NULL, v_actor_id, v_profile_id\)/);
 assert.match(create,/accounting_church_currencies/);
 assert.match(create,/accounting_currency_catalog/);
 assert.match(create,/minor_unit_exponent/);
 assert.match(create,/pricing_type/);
 assert.doesNotMatch(create,/SELECT p\.id, p\.church_id/);
 const withCapacity=body('public.create_event_with_capacity_for_branch_secure');
 assert.match(withCapacity,/create_event_for_branch_secure/);
 assert.match(withCapacity,/p_capacity NOT BETWEEN 1 AND 1000000/);
});

test('Currency options are loaded for the selected branch, not profiles.church_id',()=>{
 const pricing=body('public.get_event_pricing_options_for_branch');
 assert.match(pricing,/enabled\.church_id=p_church_id/);
 assert.match(pricing,/accounting_settings/);
 assert.match(pricing,/public\.can_create_event\(p_church_id/);
 assert.match(pricing,/p_church_id IS NULL AND public\.is_super_admin\(\)/);
 assert.doesNotMatch(pricing,/actor\.church_id/);
});

test('Draft save, list, edit and delete are locked to the selected branch',()=>{
 const save=body('public.save_event_draft_for_branch_secure');
 const list=body('public.list_event_drafts_for_branch_secure');
 const del=body('public.delete_event_draft_for_branch_secure');
 for(const text of [save,list,del]){
  assert.match(text,/v_church_id := p_church_id/);
  assert.match(text,/public\.can_create_event/);
  assert.doesNotMatch(text,/profile\.church_id/);
 }
 assert.match(migration,/RETURNS TABLE\(id uuid, church_id uuid, payload jsonb/);
 assert.match(list,/draft\.church_id, draft\.payload/);
 assert.match(save,/draft\.church_id = v_church_id/);
 assert.match(del,/v_existing_church_id = v_church_id/);
});

test('Draft publication cannot move a draft to another branch and uses branch-aware event creation',()=>{
 const publish=body('public.publish_event_draft_for_branch_secure');
 const withCapacity=body('public.publish_event_draft_with_capacity_for_branch_secure');
 assert.match(publish,/v_existing_church_id = v_church_id/);
 assert.match(publish,/create_event_for_branch_secure/);
 assert.match(withCapacity,/v_draft_church_id IS DISTINCT FROM p_church_id/);
 assert.match(withCapacity,/publish_event_draft_for_branch_secure/);
 assert.match(withCapacity,/UPDATE public\.events\s+SET capacity/);
});

test('Capacity and currency validation remain server-side on branch-specific draft operations',()=>{
 const save=body('public.save_event_draft_with_capacity_for_branch_secure');
 const publish=body('public.publish_event_draft_with_capacity_for_branch_secure');
 assert.match(save,/private\.parse_event_capacity/);
 assert.match(save,/d\.church_id IS NOT DISTINCT FROM p_church_id/);
 assert.match(publish,/private\.parse_event_capacity/);
 assert.match(migration,/public\.create_event_for_branch_secure/);
});

test('Existing single-branch RPC definitions are not replaced or dropped',()=>{
 for(const name of [
  'public.create_event_secure','public.create_event_with_capacity_secure',
  'public.save_event_draft_secure','public.list_my_event_drafts_secure',
  'public.delete_event_draft_secure','public.publish_event_draft_secure',
  'public.save_event_draft_with_capacity_secure','public.publish_event_draft_with_capacity_secure'
 ]) assert.doesNotMatch(migration,new RegExp('(CREATE OR REPLACE FUNCTION|DROP FUNCTION)[\\s\\S]*?'+name.replaceAll('.','\\.'),'i'));
});

test('Branch-specific RPCs are owned by postgres and executable only by authenticated users',()=>{
 for(const sig of [
 'public.create_event_for_branch_secure(uuid,text,text,timestamptz,text,text,text,text,text,numeric,text)',
 'public.create_event_with_capacity_for_branch_secure(uuid,text,text,timestamptz,text,text,text,text,text,numeric,text,integer)',
 'public.save_event_draft_for_branch_secure(uuid,uuid,jsonb)',
 'public.list_event_drafts_for_branch_secure(uuid)',
 'public.delete_event_draft_for_branch_secure(uuid,uuid)',
 'public.publish_event_draft_for_branch_secure(uuid,uuid)',
 'public.save_event_draft_with_capacity_for_branch_secure(uuid,uuid,jsonb)',
 'public.publish_event_draft_with_capacity_for_branch_secure(uuid,uuid)',
 'public.get_event_pricing_options_for_branch(uuid)'
 ]){
  assert.ok(migration.includes('ALTER FUNCTION '+sig+' OWNER TO postgres'),sig);
  assert.ok(migration.includes('GRANT EXECUTE ON FUNCTION '+sig+' TO authenticated'),sig);
 }
});


test('Events page inline JavaScript blocks compile without syntax errors',()=>{
 const scripts=[...eventPage.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
  .filter(match=>match[2].trim() && !/\btype\s*=\s*["']application\/(?:ld\+json|json)["']/i.test(match[1]));
 assert.ok(scripts.length>0,'Expected inline Events page scripts to validate.');
 for(let i=0;i<scripts.length;i++){
  assert.doesNotThrow(
   ()=>new vm.Script(scripts[i][2],{filename:'events-inline-script-'+i+'.js'}),
   'Events inline script '+i+' must parse.'
  );
 }
});
