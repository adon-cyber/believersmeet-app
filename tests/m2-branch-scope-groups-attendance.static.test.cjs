'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const migration=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261229260000_m2_branch_scoped_groups_attendance.sql'),'utf8');

function functionBody(name){
  const escaped=name.replaceAll('.','\\.');
  const re=new RegExp('CREATE OR REPLACE FUNCTION\\s+'+escaped+'\\b[\\s\\S]*?AS \\$function\\$([\\s\\S]*?)\\$function\\$;','i');
  const match=migration.match(re);
  assert.ok(match,'Missing replacement function: '+name);
  return match[1];
}
function policyBody(name){
  const escaped=name.replaceAll('.','\\.');
  const re=new RegExp('CREATE POLICY\\s+'+escaped+'\\b[\\s\\S]*?;','i');
  const match=migration.match(re);
  assert.ok(match,'Missing branch-scoped policy: '+name);
  return match[0];
}

test('branch helper wrappers use the signed-in account and exact branch role',()=>{
  const member=functionBody('public.is_active_branch_member');
  const manager=functionBody('public.can_manage_branch_groups');
  assert.match(member,/auth\.uid\(\)/);
  assert.match(member,/m2_finance_branch_member_is_active/);
  assert.match(manager,/m2_finance_user_has_branch_role/);
  assert.match(manager,/'branch_admin'/);
  assert.match(manager,/church_has_subscription_entitlement/);
  assert.doesNotMatch(manager,/organization_role_assignments/);
});

test('Attendance access is branch-scoped for managers, Pastors, and participants',()=>{
  for(const name of [
    'private.can_manage_attendance','private.attendance_profile_in_session',
    'public.attendance_list_sessions','public.attendance_get_session_roster','public.attendance_self_checkin'
  ]){
    const body=functionBody(name);
    assert.match(body,/m2_finance_branch_member_is_active|attendance_profile_in_session/);
    assert.doesNotMatch(body,/(?:profile|actor|recipient)\.church_id\s*=/,name+' still uses a primary church pointer');
  }
  const manage=functionBody('private.can_manage_attendance');
  assert.match(manage,/'pastor'/);
  assert.match(manage,/'branch_admin'/);
  assert.match(manage,/church_has_subscription_entitlement/);
  assert.match(functionBody('public.attendance_self_checkin'),/attendance_profile_in_session/);
});

test('Group joining, leadership assignment and moderation are limited to active branch members',()=>{
  for(const name of [
    'public.is_approved_group_member','public.join_group','private.validate_group_assignments',
    'private.can_manage_group_membership','public.get_church_group_members',
    'public.get_group_member_roster','public.get_pending_group_requests','public.review_group_membership'
  ]){
    const body=functionBody(name);
    assert.match(body,/m2_finance_branch_member_is_active|can_manage_branch_groups|is_active_branch_member/);
    assert.doesNotMatch(body,/(?:profile|actor|recipient)\.church_id\s*=/,name+' still uses a primary church pointer');
  }
  const groupAdmin=functionBody('private.can_manage_group_membership');
  assert.match(groupAdmin,/group_admin_user_id/);
  assert.match(groupAdmin,/can_manage_branch_groups/);
});

test('Group chat, video calls, notifications and call ending revalidate current branch access',()=>{
  for(const name of [
    'public.can_access_group_chat','public.get_group_member_roster_v2',
    'public.create_group_message_notification','public.can_access_group_video_call',
    'public.can_end_group_video_call','public.create_group_video_call','public.end_group_video_call'
  ]){
    const body=functionBody(name);
    assert.match(body,/m2_finance_branch_member_is_active|can_manage_branch_groups|can_access_group_chat|can_access_group_video_call|can_end_group_video_call/,name);
    assert.doesNotMatch(body,/(?:profile|actor|recipient)\.church_id\s*=/,name+' still uses a primary church pointer');
  }
  assert.match(functionBody('public.create_group_message_notification'),/m2_finance_branch_member_is_active/);
});

test('RLS and group voice storage use the same branch-scoped authorization',()=>{
  for(const policy of [
    'groups_select_approved_church','groups_insert_church_manager','groups_update_church_manager',
    'groups_delete_church_manager','group_members_select_own','group_members_delete_own_or_manager',
    'group_messages_select_members','group_messages_insert_members','group_video_call_members_read',
    'chat_voice_messages_upload_authorized','chat_voice_messages_read_authorized'
  ]) assert.ok(migration.includes('CREATE POLICY '+policy),policy);
  assert.match(policyBody('groups_select_approved_church'),/is_active_branch_member/);
  assert.match(policyBody('groups_insert_church_manager'),/can_manage_branch_groups/);
  assert.match(policyBody('group_messages_select_members'),/can_access_group_chat/);
  assert.match(policyBody('group_video_call_members_read'),/can_access_group_video_call/);
  assert.equal((migration.match(/THEN public\.can_access_group_chat/g)||[]).length,2);
});

test('Private helper access stays revoked and public wrappers are authenticated-only',()=>{
  assert.match(migration,/REVOKE ALL ON FUNCTION public\.is_active_branch_member\(uuid\)[\s\S]*?FROM PUBLIC,anon,authenticated,service_role/);
  assert.match(migration,/GRANT EXECUTE ON FUNCTION public\.is_active_branch_member\(uuid\) TO authenticated/);
  assert.match(migration,/REVOKE ALL ON FUNCTION private\.can_manage_attendance\(uuid,uuid,text\)[\s\S]*?FROM PUBLIC,anon,authenticated,service_role/);
  assert.match(migration,/REVOKE ALL ON FUNCTION private\.can_manage_group_membership\(uuid\)[\s\S]*?FROM PUBLIC,anon,authenticated,service_role/);
});
