'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const joinPage = read('join-church.html');
const signupEdge = read('supabase/functions/member-signup/index.ts');
const invitationMigration = read('supabase/migrations/20261230130000_p31_organization_member_invitations.sql');
const successPage = read('member-invitation-accepted.html');

function inlineScripts(source) {
  return [...source.matchAll(/<script>([\s\S]*?)<\/script>/g)].map((match) => match[1]);
}

test('invitation token is validated from the link and retained with the OTP hand-off', () => {
  assert.match(joinPage, /rawInvitationToken/);
  assert.match(joinPage, /INVITATION_TOKEN_PATTERN/);
  assert.match(joinPage, /invitationToken:\s*pendingMemberInvitationToken/);
  assert.match(joinPage, /const invitationToken = String\(pending\?\.invitationToken \|\| ''\)/);
  assert.match(joinPage, /pendingMemberInvitationToken = pendingJoin\.invitationToken/);
  assert.match(joinPage, /PENDING_MEMBER_JOIN_TTL_MS/);
  assert.match(joinPage, /function savePendingMemberJoin\(email, joinCode\)/);
});

test('new invitation signups use the existing email OTP and service-side invitation preflight', () => {
  const submit = joinPage.match(/form\.addEventListener\('submit',[\\s\\S]*?\\n        \\}\\);/)?.[0] || '';
  assert.match(submit, /invitationToken:\s*activeInvitationToken/);
  assert.match(submit, /joinCode:\s*activeInvitationToken \? '' : churchCode/);
  assert.match(submit, /client\.auth\.signUp\(/);
  assert.match(submit, /redirectParams\.set\('invite', activeInvitationToken\)/);
  assert.doesNotMatch(submit, /auth\.admin\.createUser/);
  assert.match(signupEdge, /check_organization_member_invitation_signup/);
  assert.match(signupEdge, /p_join_code:\s*hasInvitation \? "" : joinCode/);
  assert.match(signupEdge, /invitationTokenIsValid/);
  assert.match(signupEdge, /invitation signup is temporarily unavailable/i);
  assert.doesNotMatch(signupEdge, /auth\.admin\.createUser/);
});

test('OTP verification must complete before the invitation acceptance RPC is called', () => {
  const verify = joinPage.match(/memberVerifyButton\.addEventListener\('click',[\\s\\S]*?\\n        \\}\\);/)?.[0] || '';
  assert.match(verify, /client\.auth\.verifyOtp\(/);
  assert.match(verify, /type:\s*'email'/);
  assert.match(verify, /String\(data\.user\.email \|\| ''\).*email/);
  assert.match(verify, /acceptMemberInvitation\(client, invitationToken\)/);
  assert.ok(
    verify.indexOf('client.auth.verifyOtp(') < verify.indexOf('acceptMemberInvitation(client, invitationToken)'),
    'invitation acceptance must occur after email OTP verification'
  );
  assert.match(joinPage, /p_invitation_token:\s*invitationToken/);
  assert.match(joinPage, /member-invitation-accepted\.html\?scope=/);
});

test('ordinary church join-code flow remains isolated on its original secure RPC', () => {
  const join = joinPage.match(/async function joinChurch\(client, churchCode\) \{[\\s\\S]*?\\n        \\}/)?.[0] || '';
  assert.match(join, /join_church_by_code/);
  assert.match(join, /p_join_code:\s*churchCode/);
  assert.match(join, /localStorage\.setItem\('church_id'/);
  assert.match(join, /clearPendingMemberJoin\(\)/);
  assert.doesNotMatch(join, /accept_my_organization_member_invitation/);

  const form = joinPage.match(/form\.addEventListener\('submit',[\\s\\S]*?\\n        \\}\\);/)?.[0] || '';
  assert.match(form, /if \(!activeInvitationToken && \(!churchCode/);
  assert.match(form, /await joinChurch\(client, churchCode\)/);
});

test('the invitation success page explains organization-only and branch-only access', () => {
  assert.match(successPage, /Invitation accepted/);
  assert.match(successPage, /scope === 'branch'/);
  assert.match(successPage, /organization membership is active/);
  assert.match(successPage, /does not automatically add you to a church branch/);
  assert.match(successPage, /does not automatically grant leadership or financial permissions/);
});

test('invitation and confirmation inline scripts parse', () => {
  const pageScripts = inlineScripts(joinPage);
  assert.ok(pageScripts.length >= 1);
  for (const script of pageScripts) {
    assert.doesNotThrow(() => new vm.Script(script), 'join-church inline script must parse');
  }
  for (const script of inlineScripts(successPage)) {
    assert.doesNotThrow(() => new vm.Script(script), 'invitation confirmation script must parse');
  }
});

test('invitation acceptance is atomic and does not create leadership or finance roles', () => {
  const acceptStart = invitationMigration.indexOf('CREATE OR REPLACE FUNCTION public.accept_my_organization_member_invitation');
  const acceptEnd = invitationMigration.indexOf('$function$;', acceptStart);
  assert.ok(acceptStart >= 0 && acceptEnd > acceptStart);
  const accept = invitationMigration.slice(acceptStart, acceptEnd);
  assert.match(accept, /auth_user\.email_confirmed_at/);
  assert.match(accept, /v_auth_email IS DISTINCT FROM v_invitation_email/);
  assert.match(accept, /INSERT INTO public\.organization_memberships/);
  assert.match(accept, /INSERT INTO public\.branch_memberships/);
  assert.doesNotMatch(accept, /INSERT INTO public\.organization_role_assignments|INSERT INTO public\.branch_role_assignments|UPDATE public\.profiles\s+SET\s+church_id/i);
  assert.match(invitationMigration, /REVOKE ALL ON TABLE private\.organization_member_invitations/);
  assert.match(invitationMigration, /FORCE ROW LEVEL SECURITY/);
});
