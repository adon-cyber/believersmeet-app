'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const migration=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261229290000_m2_branch_scoped_event_banner_storage.sql'),'utf8');
const drafts=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261229280000_m2_branch_selected_event_creation_and_drafts.sql'),'utf8');
const page=fs.readFileSync(path.join(__dirname,'../events.html'),'utf8');

test('Events bucket exists and remains public for attendee banner rendering',()=>{
 assert.match(migration,/INSERT INTO storage\.buckets/);
 assert.match(migration,/VALUES\('events','events',true,5242880/);
 assert.match(migration,/image\/jpeg/);
 assert.match(migration,/image\/png/);
 assert.match(migration,/image\/webp/);
});

test('Banner uploads require an authenticated branch or platform scope',()=>{
 const upload=migration.slice(migration.indexOf('CREATE POLICY event_banners_authorized_upload'),migration.indexOf('DROP POLICY IF EXISTS event_banners_authorized_delete'));
 assert.match(upload,/bucket_id='events'/);
 assert.match(upload,/split_part\(name,'_',2\)=auth\.uid\(\)::text/);
 assert.match(upload,/public\.can_create_event/);
 assert.match(upload,/public\.is_super_admin/);
 assert.match(upload,/name ~\*/);
});

test('Banner deletes remain limited to an authorized owner branch or Super Admin',()=>{
 const del=migration.slice(migration.indexOf('CREATE POLICY event_banners_authorized_delete'));
 assert.match(del,/public\.can_create_event/);
 assert.match(del,/public\.is_super_admin/);
 assert.match(del,/bucket_id='events'/);
});

test('Draft banner paths carry branch, uploader and bounded filename metadata',()=>{
 assert.match(drafts,/v_image_path !~\* '\^events\/\(/);
 assert.match(drafts,/platform\)_\(/);
 assert.match(drafts,/\[0-9\]\{1,16\}_\[A-Za-z0-9\._-\]\{1,180\}/);
});

test('Events UI creates banner paths in the selected branch namespace',()=>{
 assert.match(page,/const branchId = currentEventDraftId \? currentEventDraftBranchId : activeEventBranchId/);
 assert.match(page,/const branchPath = branchId \|\| 'platform'/);
 assert.match(page,/events\/' \+ branchPath \+ '_' \+ loggedInUser\.id/);
});
