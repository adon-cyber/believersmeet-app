'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const migration=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261229240000_m2_pastoral_care_branch_scope.sql'),'utf8');
function body(schema,name){
 const start=migration.indexOf('CREATE OR REPLACE FUNCTION '+schema+'.'+name);
 assert.ok(start>=0,'missing '+schema+'.'+name);
 const marker=migration.indexOf('AS $function$',start),end=migration.indexOf('$function$;',marker);
 assert.ok(marker>start&&end>marker,'incomplete '+name);
 return migration.slice(marker+13,end);
}
test('Pastoral Care access uses exact branch membership and explicit branch roles',()=>{
 const member=body('private','m2_pastoral_care_branch_member_is_active');
 const access=body('public','can_view_assigned_pastoral_care_request');
 const admin=body('public','can_manage_pastoral_care_configuration');
 assert.match(member,/bm\.church_id=c\.id/);
 assert.match(member,/bm\.membership_status='active'/);
 assert.match(member,/profile_status_snapshot='active'/);
 assert.match(access,/m2_pastoral_care_user_has_branch_role\(auth\.uid\(\),r\.church_id,'pastor'\)/);
 assert.match(admin,/m2_pastoral_care_user_has_branch_role\(auth\.uid\(\),p_church_id,'branch_admin'\)/);
 assert.doesNotMatch(access,/p\.church_id|p\.role/);
});
test('Branch membership or Pastor-role loss cleans only the affected branch',()=>{
 const close=body('private','m2_pastoral_care_close_branch_access');
 assert.match(close,/route\.pastor_profile_id=p_user_id/);
 assert.match(close,/route\.church_id=p_church_id/);
 assert.match(close,/r\.requester_profile_id=p_user_id AND r\.church_id=p_church_id/);
 assert.match(close,/retention_days_snapshot/);
 assert.match(migration,/AFTER UPDATE OF membership_status ON public\.branch_memberships/);
 assert.match(migration,/AFTER DELETE ON public\.branch_memberships/);
 assert.match(migration,/AFTER UPDATE OF assignment_status ON public\.branch_role_assignments/);
});
test('Primary branch and legacy global role changes do not run global Pastoral Care cleanup',()=>{
 const sync=body('public','sync_pastoral_care_profile_eligibility');
 assert.doesNotMatch(sync,/NEW\.church_id|OLD\.church_id|NEW\.role/);
 assert.match(sync,/NEW\.status IS DISTINCT FROM 'active'/);
 assert.match(sync,/NEW\.is_blocked/);
});
test('Global block/deactivation closes all branches and honors request retention snapshots',()=>{
 const global=body('private','m2_pastoral_care_global_profile_cleanup');
 assert.match(global,/route\.pastor_profile_id=p_user_id/);
 assert.match(global,/recipient_profile_id=p_user_id/);
 assert.match(global,/r\.requester_profile_id=p_user_id/);
 assert.match(global,/retention_days_snapshot/);
});
test('Inbox, scheduling, appointment actions and confidential notes require current exact-branch Pastor access',()=>{
 for(const name of ['schedule_my_pastoral_care_appointment','update_my_pastoral_care_appointment_status','add_my_pastoral_care_follow_up_note','get_my_pastoral_care_follow_up_notes']){
  assert.match(body('public',name),/m2_pastoral_care_user_has_branch_role/);
 }
 assert.match(body('public','get_my_pastoral_care_inbox'),/can_view_assigned_pastoral_care_request/);
 const inbox=body('public','get_my_pastoral_care_inbox');
 assert.match(inbox,/m2_pastoral_care_user_has_branch_role\(\s*v_actor_id,\s*r\.church_id,\s*'pastor'\s*\)/);
});
test('Requester appointment responses and reminders require branch membership, not primary profile church',()=>{
 assert.match(body('public','respond_to_my_pastoral_care_appointment'),/member_branch\.church_id=a\.church_id/);
 const worker=body('public','run_pastoral_care_appointment_reminder_job');
 assert.match(worker,/m2_pastoral_care_branch_member_is_active/);
 assert.match(worker,/m2_pastoral_care_user_has_branch_role/);
 assert.doesNotMatch(worker,/recipient\.church_id = appointment\.church_id/);
});
test('Branch-aware route roster, intake policy and request submission overloads are available',()=>{
 assert.match(migration,/get_pastoral_care_route_roster\(p_church_id uuid\)/);
 assert.match(migration,/get_pastoral_care_intake_policy\(p_church_id uuid\)/);
 assert.match(migration,/submit_pastoral_care_request\(p_church_id uuid/);
 assert.match(migration,/GRANT EXECUTE ON FUNCTION public\.get_pastoral_care_route_roster\(uuid\) TO authenticated/);
 assert.match(migration,/GRANT EXECUTE ON FUNCTION public\.get_pastoral_care_intake_policy\(uuid\) TO authenticated/);
 assert.match(migration,/GRANT EXECUTE ON FUNCTION public\.submit_pastoral_care_request\(uuid,text,text\) TO authenticated/);
 const submit=body('public','submit_pastoral_care_request');
 assert.match(submit,/m2_pastoral_care_user_has_branch_role\(pastor\.id,v_church_id,'pastor'\)/);
 assert.doesNotMatch(submit,/pastor\.church_id|pastor\.role\s*=/);
});
