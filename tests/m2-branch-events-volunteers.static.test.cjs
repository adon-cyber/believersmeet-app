'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const migration=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261229270000_m2_branch_scoped_event_authorization.sql'),'utf8');

function body(name){
 const escaped=name.replaceAll('.','\\.');
 const re=new RegExp('CREATE OR REPLACE FUNCTION\\s+'+escaped+'\\b[\\s\\S]*?AS \\$function\\$([\\s\\S]*?)\\$function\\$;','i');
 const found=migration.match(re);
 assert.ok(found,'Missing replacement function: '+name);
 return found[1];
}
function policy(name){
 const re=new RegExp('CREATE POLICY\\s+'+name+'\\b[\\s\\S]*?;','i');
 const found=migration.match(re);
 assert.ok(found,'Missing policy: '+name);
 return found[0];
}

test('Event management is available only to Branch Admin/Event Manager in an exact active entitled branch',()=>{
 const helper=body('public.can_manage_branch_events');
 assert.match(helper,/branch_admin/);
 assert.match(helper,/event_manager/);
 assert.match(helper,/m2_finance_branch_member_is_active/);
 assert.match(helper,/bm\.is_approved IS TRUE/);
 assert.match(helper,/church_has_subscription_entitlement/);
 assert.match(helper,/actor\.role='admin'/);
 assert.match(helper,/actor\.role='church_admin'/);
 assert.doesNotMatch(helper,/organization_role_assignments/);
 const canManage=body('public.can_manage_event');
 assert.match(canManage,/can_manage_branch_events/);
 assert.match(canManage,/actor\.role='admin'/);
 assert.match(canManage,/actor\.role='church_admin'/);
 assert.match(canManage,/is_super_admin/);
 assert.match(canManage,/e\.host_church_id/);
});

test('Event creation preserves creator identity and legacy primary-branch gates',()=>{
 const create=body('public.can_create_event');
 assert.match(create,/p_created_by IS NULL OR p_created_by=auth\.uid\(\)/);
 assert.match(create,/p_user_id IS NULL OR p_user_id=auth\.uid\(\)/);
 assert.match(create,/can_manage_branch_events/);
 assert.match(create,/actor\.church_id=p_church_id/);
 assert.match(create,/actor\.is_approved IS TRUE/);
 assert.match(create,/can_manage_church_content/);
 assert.match(create,/is_super_admin/);
});

test('Event visibility supports approved branch memberships, host/receiving branches and individual invites',()=>{
 const view=body('public.can_view_event');
 assert.match(view,/branch_memberships/);
 assert.match(view,/bm\.is_approved IS TRUE/);
 assert.match(view,/m2_finance_branch_member_is_active/);
 assert.match(view,/e\.church_id/);
 assert.match(view,/e\.host_church_id/);
 assert.match(view,/invited_church_ids/);
 assert.match(view,/event_invitations/);
 assert.match(view,/e\.church_id IS NULL AND e\.host_church_id IS NULL/);
});

test('Venue ticket attendee lookup uses event-branch membership while invitations remain cross-church',()=>{
 const search=body('public.search_event_ticket_members');
 assert.match(search,/can_manage_event/);
 assert.match(search,/branch_memberships/);
 assert.match(search,/bm\.church_id=v_church_id/);
 assert.match(search,/bm\.is_approved IS TRUE/);
 assert.doesNotMatch(search,/p\.church_id=v_church_id/);
 assert.doesNotMatch(migration,/CREATE OR REPLACE FUNCTION public\.(invite_member_to_event|search_event_invitable_members)/);
});

test('Branch selector RPC lists only branch Event Managers/Branch Admins and legacy primary admins',()=>{
 const list=body('public.list_my_event_management_branches');
 assert.match(list,/branch_admin/);
 assert.match(list,/event_manager/);
 assert.match(list,/membership_status='active'/);
 assert.match(list,/bm\.is_approved IS TRUE/);
 assert.match(list,/role='admin'/);
 assert.match(list,/role='church_admin'/);
 assert.match(list,/public\.is_super_admin/);
 assert.doesNotMatch(list,/organization_role_assignments/);
});

test('Volunteer manager RPCs and RLS use branch event authority without changing signup ownership',()=>{
 for(const name of [
  'public.get_admin_volunteer_roster',
  'public.get_admin_church_volunteer_signups',
  'public.get_admin_slot_volunteer_signups'
 ]) assert.match(body(name),/can_manage_branch_events/);
 for(const name of [
  'volunteer_roster_authenticated_select','volunteer_roster_manager_insert',
  'volunteer_roster_manager_delete','volunteer_signups_manager_select'
 ]) assert.match(policy(name),/can_manage_branch_events/);
 assert.match(migration,/DROP POLICY IF EXISTS volunteer_signups_manager_select/);
 assert.doesNotMatch(migration,/DROP POLICY IF EXISTS volunteer_signups_own_(select|insert|delete)/);
 assert.doesNotMatch(migration,/has_church_financial_permission/);
});

test('Migration preserves hardened function ownership and authenticated-only grants',()=>{
 for(const sig of [
  'public.can_manage_branch_events(uuid)','public.can_manage_event(uuid)',
  'public.can_create_event(uuid,uuid,uuid,uuid)','public.can_view_event(uuid)',
  'public.list_my_event_management_branches()'
 ]) assert.ok(migration.includes('ALTER FUNCTION '+sig+' OWNER TO postgres'),sig);
 assert.match(migration,/REVOKE ALL ON FUNCTION public\.can_manage_branch_events\(uuid\)[\s\S]*?FROM PUBLIC,anon,authenticated,service_role/);
 assert.match(migration,/GRANT EXECUTE ON FUNCTION public\.can_manage_branch_events\(uuid\) TO authenticated/);
});
