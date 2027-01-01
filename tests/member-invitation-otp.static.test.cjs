'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/\r\n/g, '\n');
const joinPage = read('join-church.html');
const signupEdge = read('supabase/functions/member-signup/index.ts');
const invitationMigration = read('supabase/migrations/20270101160000_p31_organization_member_invitations.sql');
const successPage = read('member-invitation-accepted.html');
const governancePage = read('organization-governance.html');

function getBlock(source, startText, endText) {
  const start = source.indexOf(startText);
  const end = source.indexOf(endText, start);
  return start >= 0 && end > start ? source.slice(start, end) : '';
}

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

test('new invitation signups use existing email OTP and service-side invitation preflight', () => {
  const submit = getBlock(joinPage, "form.addEventListener('submit'", "\n        });");
  assert.ok(submit.length > 0, 'member signup submit handler must be present');
  assert.match(submit, /signupPreflightBody\.invitationToken = activeInvitationToken/);
  assert.match(submit, /joinCode:\s*activeInvitationToken \? '' : churchCode/);
  assert.match(submit, /client\.auth\.signUp\(/);
  assert.match(submit, /redirectParams\.set\('invite', activeInvitationToken\)/);
  assert.doesNotMatch(submit, /auth\.admin\.createUser/);
  assert.match(signupEdge, /check_organization_member_invitation_signup/);
  assert.match(signupEdge, /p_join_code:\s*hasInvitation \? "" : joinCode/);
  assert.match(signupEdge, /invitationTokenIsValid/);
  assert.match(signupEdge, /request_allowed/);
  assert.doesNotMatch(signupEdge, /auth\.admin\.createUser/);
});

test('OTP verification must complete before the invitation acceptance RPC is called', () => {
  const verify = getBlock(joinPage, "memberVerifyButton.addEventListener('click'", "\n        });\n\n        memberResendButton");
  assert.ok(verify.length > 0, 'OTP verification handler must be present');
  assert.match(verify, /client\.auth\.verifyOtp\(/);
  assert.match(verify, /type:\s*'email'/);
  assert.match(verify, /String\(data\.user\.email \|\| ''\)/);
  assert.match(verify, /acceptMemberInvitation\(client, invitationToken\)/);
  assert.ok(
    verify.indexOf('client.auth.verifyOtp(') < verify.indexOf('acceptMemberInvitation(client, invitationToken)'),
    'invitation acceptance must occur after email OTP verification'
  );
  assert.match(joinPage, /p_invitation_token:\s*invitationToken/);
  assert.match(joinPage, /member-invitation-accepted\.html\?scope=/);
});

test('ordinary church join-code flow remains isolated on its original secure RPC', () => {
  const join = getBlock(joinPage, 'async function joinChurch(client, churchCode) {', '\n        async function acceptMemberInvitation');
  assert.ok(join.length > 0, 'legacy church join function must remain present');
  assert.match(join, /join_church_by_code/);
  assert.match(join, /p_join_code:\s*churchCode/);
  assert.match(join, /localStorage\.setItem\('church_id'/);
  assert.match(join, /clearPendingMemberJoin\(\)/);
  assert.doesNotMatch(join, /accept_my_organization_member_invitation/);

  const submit = getBlock(joinPage, "form.addEventListener('submit'", "\n        });");
  assert.match(submit, /if \(!activeInvitationToken && \(!churchCode/);
  assert.match(submit, /await joinChurch\(client, churchCode\)/);
});

test('a verified existing account may accept an invitation without changing its primary church pointer', () => {
  const submit = getBlock(joinPage, "form.addEventListener('submit'", "\n        });");
  assert.match(submit, /if \(activeInvitationToken\)\s*\{\s*await acceptMemberInvitation\(client, activeInvitationToken\)/);
  assert.match(joinPage, /if \(pendingJoin\.invitationToken\)\s*\{\s*updateFormForSession\(pendingSession, pendingProfile\);\s*await acceptMemberInvitation/);
  const accept = getBlock(joinPage, 'async function acceptMemberInvitation', '\n        function showMemberEmailVerification');
  assert.match(accept, /accept_my_organization_member_invitation/);
  assert.doesNotMatch(accept, /localStorage\.setItem\('church_id'/);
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


test('Governance invitation UI shares one-time links and keeps tokens out of the invitation list', () => {
  assert.match(governancePage, /Member invitations/);
  assert.match(governancePage, /create_my_organization_member_invitation/);
  assert.match(governancePage, /list_my_organization_member_invitations/);
  assert.match(governancePage, /revoke_my_organization_member_invitation/);
  assert.match(governancePage, /actorCanManageBranch\(branch\.church_id\)/);
  assert.match(governancePage, /navigator\.clipboard\.writeText\(link\)/);
  assert.match(governancePage, /Create a one-time link and share it/);
  assert.match(governancePage, /The token will not appear again in the invitation list/);
  const invitationList = getBlock(governancePage, 'function renderInvitations(invitations)', 'async function submitCreateInvitation');
  assert.ok(invitationList.length > 0);
  assert.doesNotMatch(invitationList, /invitation_token/);
  assert.match(governancePage, /inviteUrl\.searchParams\.set\('invite', data\.invitation_token\)/);
  const scripts = inlineScripts(governancePage);
  assert.equal(scripts.length, 1, 'expected one inline Governance page script');
  assert.doesNotThrow(() => new vm.Script(scripts[0]), 'Governance invitation controls script must parse');
});
