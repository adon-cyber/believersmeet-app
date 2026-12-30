const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Singles Corner pages, client modules, and feature artwork are removed', () => {
    for (const relative of [
        'singles-corner.html',
        'js/singles-corner.js',
        'js/singles-corner-discovery.js',
        'js/singles-corner-validation.js',
        'images/events/singles-meetup.svg'
    ]) {
        assert.equal(fs.existsSync(path.join(root, relative)), false, relative + ' must be absent');
    }
});

test('Legacy and workspace navigation no longer exposes Singles Corner', () => {
    for (const relative of ['js/nav.js', 'js/workspace-nav.js', 'member-menu.html']) {
        assert.doesNotMatch(read(relative), /singles-corner\.html|Singles Corner/i, relative);
    }
});

test('the Staging shutdown migration disables direct table, RPC, and photo access without dropping data', () => {
    const migration = read('supabase/migrations/20261209100320_disable_singles_corner_module.sql');
    assert.match(migration, /UPDATE private\.singles_discovery_settings[\s\S]*?discovery_enabled = false/);
    assert.match(migration, /REVOKE ALL PRIVILEGES ON TABLE/);
    assert.match(migration, /REVOKE EXECUTE ON FUNCTION/);
    assert.match(migration, /DROP POLICY %I ON storage\.objects/);
    assert.doesNotMatch(migration, /DROP TABLE|TRUNCATE|DELETE FROM public\.singles/i);
    assert.match(migration, /stored objects remain intact/i);
});

test('all previously applied Singles Corner migrations remain available for history and rollback planning', () => {
    const migrations = [
        '20261202110000_singles_foundation.sql',
        '20261203081339_singles_consent_activation_and_faith_write_hardening.sql',
        '20261204124706_singles_foundation_forward_hardening.sql',
        '20261204135914_singles_consent_document_approval_and_activation_hardening.sql',
        '20261204143807_singles_consent_documents_authenticated_read_rpc.sql',
        '20261204195346_singles_discovery_matching_foundation.sql',
        '20261209091218_singles_block_report_profile_hardening.sql'
    ];
    for (const relative of migrations) {
        assert.equal(fs.existsSync(path.join(root, 'supabase/migrations', relative)), true, relative);
    }
});

test('the applied Singles Foundation migration retains Staging consent, reporting and photo-visibility safeguards', () => {
    const sql = read('supabase/migrations/20261202110000_singles_foundation.sql');

    for (const field of ['document_version', 'document_title', 'document_body']) {
        assert.ok(
            sql.includes(field + " ~ '[^[:space:]]'"),
            field + ' must reject whitespace-only consent-document values'
        );
    }

    assert.match(sql, /CONSTRAINT singles_reports_resolution_note_required CHECK/);
    assert.match(sql, /report_status NOT IN \('resolved', 'dismissed'\)/);
    assert.match(sql, /resolution_note IS NOT NULL AND resolution_note ~ '\[\^\[:space:\]\]'/);

    const photoVisibility = sql.match(
        /CREATE OR REPLACE FUNCTION public\.can_view_singles_photo\(p_photo_id uuid\)[\s\S]*?\$function\$;/
    )?.[0];
    assert.ok(photoVisibility, 'expected the photo visibility security-definer function');
    assert.match(photoVisibility, /moderation_status IN \('pending', 'approved', 'rejected'\)/);
    assert.match(photoVisibility, /public\.is_super_admin\(\)/);
    assert.match(photoVisibility, /public\.singles_has_current_consents\(/);
    assert.match(photoVisibility, /public\.singles_has_current_photo_consent\(/);
    assert.doesNotMatch(photoVisibility, /viewer_singles|viewer_account/);

    assert.match(sql, /CREATE POLICY singles_profile_photos_select_visibility_guard[\s\S]*?AS RESTRICTIVE FOR SELECT TO authenticated/);
    assert.match(sql, /CREATE POLICY singles_photos_select_visibility_guard[\s\S]*?AS RESTRICTIVE FOR SELECT TO authenticated/);
    assert.match(sql, /CREATE POLICY singles_photos_select_anonymous_guard[\s\S]*?AS RESTRICTIVE FOR SELECT TO anon/);
});
