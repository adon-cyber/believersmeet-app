/**
 * Singles Corner discovery, likes, mutual connections and safety actions.
 * Other members' profile and match data are read only through authenticated,
 * privacy-filtered RPCs. This module never queries another member's profile.
 */
(function () {
'use strict';
const FIELDS={gender_identity:'Gender identity',relationship_intention:'Relationship intention',bio:'Bio',occupation:'Occupation',interests:'Interests',country_code:'Country',region:'Region'};
const state={user:null,ageGate:null,profile:null,documents:{},latest:{},settings:{discovery_enabled:false,visible_fields:[]},profiles:[],matches:[],error:null,busy:false};
function client(){return window.sbClient||window.supabaseClient||null;}
async function waitClient(){for(let i=0;i<25;i+=1){if(client())return client();await new Promise(r=>window.setTimeout(r,150));}return null;}
function esc(v){return String(v==null?'':v).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));}
function notify(v,t){const e=document.getElementById('singles-status-banner');if(!e)return;const c=t==='error'?'border-red-200 bg-red-50 text-red-800':t==='success'?'border-emerald-200 bg-emerald-50 text-emerald-800':t==='warn'?'border-amber-200 bg-amber-50 text-amber-900':'border-blue-200 bg-blue-50 text-blue-900';e.className='rounded-xl border px-4 py-3 text-sm '+c;e.textContent=v;e.hidden=!v;}
function safeError(error,fallback){return window.SinglesCornerValidation?window.SinglesCornerValidation.formatError(error,fallback):fallback;}
function setBusy(v,id){state.busy=!!v;const b=id?document.getElementById(id):null;if(b)b.disabled=state.busy;}
function hasGrant(type){const g=state.latest[type],d=state.documents[type];return !!(g&&d&&g.consent_action==='granted'&&g.document_version===d.document_version&&g.document_sha256===d.document_sha256&&d.is_approved===true&&/^[0-9a-f]{64}$/.test(String(d.document_sha256||'')));}
function hasCore(){return ['singles_participation','faith_data_processing','terms_acceptance','privacy_notice'].every(hasGrant);}
function hasLiveDiscovery(){const d=state.documents.profile_discovery;return hasGrant('profile_discovery')&&d&&!/-draft$/i.test(String(d.document_version||''));}
function eligible(){return !!(state.ageGate&&state.profile&&state.profile.profile_status==='active'&&state.profile.christian_declaration===true&&hasCore()&&hasLiveDiscovery());}
async function refresh(){
 const sb=client();if(!sb||!state.user)return;
 const r=await Promise.all([
  sb.from('singles_age_gate').select('user_id,attested_at').eq('user_id',state.user.id).maybeSingle(),
  sb.from('singles_profiles').select('profile_status,christian_declaration').eq('user_id',state.user.id).maybeSingle(),
  sb.from('singles_consents').select('consent_type,consent_action,document_version,document_sha256,recorded_at').eq('user_id',state.user.id).order('recorded_at',{ascending:false}),
  sb.rpc('get_singles_consent_documents'),
  sb.rpc('get_singles_my_discovery_settings')
 ]);
 const fail=r.find(x=>x.error);if(fail){const n=document.getElementById('singles-discovery-settings-note');if(n)n.textContent=safeError(fail.error,'Discovery is temporarily unavailable. Please refresh and try again.');const l=document.getElementById('singles-discovery-list');if(l)l.innerHTML='<p class="text-sm text-amber-800">Discovery is temporarily unavailable. Private profile and safety tools remain available.</p>';return;}
 state.ageGate=r[0].data||null;state.profile=r[1].data||null;state.latest={};state.documents={};
 (r[2].data||[]).forEach(x=>{if(!state.latest[x.consent_type])state.latest[x.consent_type]=x;});
 (r[3].data||[]).filter(x=>x.is_current===true).forEach(x=>{state.documents[x.consent_type]=x;});
 state.settings=(r[4].data||[])[0]||{discovery_enabled:false,visible_fields:[]};
 state.profiles=[];state.matches=[];state.error=null;
 if(state.settings.discovery_enabled&&eligible()){
  const pair=await Promise.all([sb.rpc('get_singles_discovery_profiles',{p_limit:20,p_offset:0}),sb.rpc('list_my_singles_matches')]);
  const err=pair[0].error||pair[1].error;if(err){state.error=safeError(err,'Discovery is temporarily unavailable. Please refresh and try again.');}else{state.profiles=pair[0].data||[];state.matches=pair[1].data||[];}
 }
 render();
}
function selectedFields(){return Array.from(document.querySelectorAll('input[name="singles-discovery-field"]:checked')).map(x=>x.value);}
function renderSettings(){
 const n=document.getElementById('singles-discovery-settings-note'),toggle=document.getElementById('singles-discovery-enabled'),save=document.getElementById('singles-discovery-settings-submit');
 const enabled=state.settings.discovery_enabled===true,ok=eligible(),selected=new Set(state.settings.visible_fields||[]);
 document.querySelectorAll('input[name="singles-discovery-field"]').forEach(x=>{x.checked=selected.has(x.value);x.disabled=!ok&&!enabled;});
 if(toggle){toggle.checked=enabled;toggle.disabled=!ok&&!enabled;}if(save)save.disabled=!ok&&!enabled;
 if(!n)return;
 if(!state.ageGate)n.textContent='Complete the adult age attestation first.';
 else if(!state.profile)n.textContent='Create your private Singles profile first.';
 else if(state.profile.profile_status!=='active')n.textContent='Activate your private Singles profile before enabling discovery. Paused or moderated profiles remain hidden.';
 else if(!hasCore()||state.profile.christian_declaration!==true)n.textContent='Complete the four current core activation consents and your voluntary faith declaration before enabling discovery.';
 else if(!hasGrant('profile_discovery'))n.textContent='Read and grant the separate profile-discovery consent before choosing visibility.';
 else if(!hasLiveDiscovery())n.textContent='The current discovery consent is still a draft. Discovery remains closed until a non-draft version is published and approved.';
 else if(state.error)n.textContent=state.error;
 else n.textContent=enabled?'Discovery is enabled. Your display name, calculated age and only the optional fields you selected are visible to eligible members.':'Your profile is hidden. Choose optional fields and enable discovery when ready.';
}
function detailHtml(p){
 const a=[[FIELDS.gender_identity,p.gender_identity],[FIELDS.relationship_intention,p.relationship_intention],[FIELDS.bio,p.bio],[FIELDS.occupation,p.occupation],[FIELDS.interests,Array.isArray(p.interests)?p.interests.join(', '):p.interests],[FIELDS.country_code,p.country_code],[FIELDS.region,p.region]];
 return a.filter(x=>x[1]!=null&&String(x[1]).trim()!=='').map(x=>'<div class="mt-2"><dt class="text-xs font-semibold uppercase tracking-wide text-slate-500">'+esc(x[0])+'</dt><dd class="text-sm text-slate-700 whitespace-pre-wrap break-words">'+esc(x[1])+'</dd></div>').join('');
}
function card(p,matched){
 const id=esc(p.discovery_id);let actions;
 if(matched)actions='<button type="button" class="bm-btn-secondary" data-end-match-id="'+esc(p.match_id)+'">End connection</button><button type="button" class="bm-btn-secondary" data-discovery-action="block" data-discovery-id="'+id+'">Block</button><button type="button" class="bm-btn-secondary" data-discovery-action="report" data-discovery-id="'+id+'">Report</button>';
 else actions='<button type="button" class="bm-btn-primary" data-discovery-action="like" data-discovery-id="'+id+'">Like</button><button type="button" class="bm-btn-secondary" data-discovery-action="pass" data-discovery-id="'+id+'">Pass</button><button type="button" class="bm-btn-secondary" data-discovery-action="block" data-discovery-id="'+id+'">Block</button><button type="button" class="bm-btn-secondary" data-discovery-action="report" data-discovery-id="'+id+'">Report</button>';
 return '<article class="rounded-xl border border-slate-200 bg-white p-4 shadow-sm"><div class="flex items-start justify-between gap-3"><div><h4 class="text-base font-bold text-slate-900">'+esc(p.display_name)+'</h4><p class="mt-1 text-sm text-slate-600">'+(Number.isInteger(p.age)?esc(p.age)+' years old':'Age unavailable')+'</p></div><span class="rounded-full bg-blue-50 px-3 py-1 text-xs font-semibold text-blue-800">'+(matched?'Mutual like':'Singles Corner')+'</span></div><dl class="mt-3">'+detailHtml(p)+'</dl>'+(matched?'<p class="mt-2 text-xs text-slate-500">Connected '+esc(new Date(p.matched_at).toLocaleDateString())+'</p>':'')+'<div class="mt-4 flex flex-wrap gap-2">'+actions+'</div></article>';
}
function renderProfiles(){
 const e=document.getElementById('singles-discovery-list');if(!e)return;
 if(!eligible())e.innerHTML='<p class="text-sm text-slate-600">Your profile is not eligible for discovery yet. Complete the age, activation and separate live discovery-consent requirements above.</p>';
 else if(!state.settings.discovery_enabled)e.innerHTML='<p class="text-sm text-slate-600">Your profile is hidden. Enable discovery in your visibility settings when ready.</p>';
 else if(state.error)e.innerHTML='<p class="text-sm text-amber-800">'+esc(state.error)+'</p>';
 else if(!state.profiles.length)e.innerHTML='<p class="text-sm text-slate-600">No eligible profiles match your mutual age, gender, relationship and location preferences right now.</p>';
 else e.innerHTML=state.profiles.map(p=>card(p,false)).join('');
}
function renderMatches(){
 const e=document.getElementById('singles-matches-list');if(!e)return;
 if(!eligible()||!state.settings.discovery_enabled)e.innerHTML='<p class="text-sm text-slate-600">Enable discovery with your current separate consent to view mutual connections.</p>';
 else if(state.error)e.innerHTML='<p class="text-sm text-amber-800">'+esc(state.error)+'</p>';
 else if(!state.matches.length)e.innerHTML='<p class="text-sm text-slate-600">No mutual connections yet. A connection appears only after both members like one another.</p>';
 else e.innerHTML=state.matches.map(m=>card(m,true)).join('');
}
function render(){renderSettings();renderProfiles();renderMatches();}
async function saveSettings(ev){
 ev.preventDefault();if(state.busy)return;const enabled=document.getElementById('singles-discovery-enabled')?.checked===true;
 if(enabled&&!eligible()){notify('Complete the current activation requirements and grant a separate live profile-discovery consent before enabling visibility.','warn');return;}
 try{setBusy(true,'singles-discovery-settings-submit');const r=await client().rpc('set_singles_discovery_settings',{p_discovery_enabled:enabled,p_visible_fields:selectedFields()});if(r.error)throw r.error;notify(enabled?'Your discovery visibility settings are saved and discovery is enabled.':'Discovery is off. Your profile is hidden from other members.','success');await refresh();}
 catch(e){notify(safeError(e,'Could not save discovery settings. Please try again.'),'error');}finally{setBusy(false,'singles-discovery-settings-submit');}
}
async function cardAction(ev){
 const b=ev.target.closest('[data-discovery-action]');if(!b||state.busy)return;const a=b.getAttribute('data-discovery-action'),id=b.getAttribute('data-discovery-id');if(!id)return;
 if(a==='report'){const f=document.getElementById('singles-report-form'),n=document.getElementById('singles-report-target-note');if(f)f.dataset.discoveryId=id;if(n)n.textContent='A discovery profile is selected. The member account ID is resolved by the server.';f?.scrollIntoView({behavior:'smooth',block:'center'});document.getElementById('singles-report-reason')?.focus();return;}
 if(a==='block'){if(!window.confirm('Block this member? Both profiles will be hidden from one another and any active connection will end.'))return;try{setBusy(true);const r=await client().rpc('block_singles_member',{p_target_id:id,p_target_is_discovery_id:true});if(r.error)throw r.error;notify('Member blocked. They will no longer appear in your discovery results.','success');await refresh();}catch(e){notify(safeError(e,'Could not block this member. Please try again.'),'error');}finally{setBusy(false);}return;}
 if(a!=='like'&&a!=='pass')return;
 try{setBusy(true);const r=await client().rpc('record_singles_interest',{p_discovery_id:id,p_action:a});if(r.error)throw r.error;const row=Array.isArray(r.data)?r.data[0]:r.data;notify(row&&row.is_match?'It is a mutual connection! Both members have liked one another.':(a==='like'?'Like recorded.':'Profile passed.'),'success');await refresh();}
 catch(e){notify(safeError(e,'Could not record your choice. Please try again.'),'error');}finally{setBusy(false);}
}
async function endMatch(ev){
 const b=ev.target.closest('[data-end-match-id]');if(!b||state.busy)return;const id=b.getAttribute('data-end-match-id');if(!id||!window.confirm('End this connection? It will be removed from active connections.'))return;
 try{setBusy(true);const r=await client().rpc('end_singles_match',{p_match_id:id});if(r.error)throw r.error;notify('Connection ended.','success');await refresh();}catch(e){notify(safeError(e,'Could not end this connection. Please try again.'),'error');}finally{setBusy(false);}
}
async function reportDiscovery(ev){
 const f=ev.currentTarget,id=f.dataset.discoveryId;if(!id)return;ev.preventDefault();ev.stopImmediatePropagation();if(state.busy)return;
 const reason=document.getElementById('singles-report-reason')?.value||'',details=document.getElementById('singles-report-details')?.value.trim()||null;
 try{setBusy(true);const r=await client().rpc('report_singles_member',{p_discovery_id:id,p_reason:reason,p_details:details});if(r.error)throw r.error;delete f.dataset.discoveryId;f.reset();const n=document.getElementById('singles-report-target-note');if(n)n.textContent='No discovery profile selected. You may also enter a known member ID above.';notify('Safety report submitted.','success');}catch(e){notify(safeError(e,'Could not submit the report. Please try again.'),'error');}finally{setBusy(false);}
}
function bind(){
 document.getElementById('singles-discovery-settings-form')?.addEventListener('submit',saveSettings);
 document.getElementById('singles-discovery-list')?.addEventListener('click',cardAction);
 document.getElementById('singles-matches-list')?.addEventListener('click',cardAction);
 document.getElementById('singles-matches-list')?.addEventListener('click',endMatch);
 document.getElementById('singles-report-form')?.addEventListener('submit',reportDiscovery,true);
 document.getElementById('singles-discovery-refresh')?.addEventListener('click',async()=>{if(state.busy)return;try{setBusy(true,'singles-discovery-refresh');await refresh();notify('Discovery and connections refreshed.','success');}catch(e){notify(safeError(e,'Could not refresh discovery. Please try again.'),'error');}finally{setBusy(false,'singles-discovery-refresh');}});
}
async function init(){try{const sb=await waitClient();if(!sb)return;const r=await sb.auth.getUser();if(r.error||!r.data.user)return;state.user=r.data.user;bind();await refresh();}catch(e){const n=document.getElementById('singles-discovery-settings-note');if(n)n.textContent=safeError(e,'Discovery is temporarily unavailable. Please refresh and try again.');}}
document.addEventListener('DOMContentLoaded',init);
})();
