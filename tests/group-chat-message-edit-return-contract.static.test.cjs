'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

const sources = [
    'supabase/migrations/20261222150000_platform_ux_workflow_upgrade.sql',
    'supabase/migrations/20261223072952_20261223170000_group_chat_message_editing.sql',
    'supabase/migrations/20261223073327_20261223173000_prevent_editing_chat_media.sql'
];

function editFunctionDefinition(source, filename) {
    const start = source.indexOf('CREATE OR REPLACE FUNCTION public.edit_my_message(');
    assert.notEqual(start, -1, filename + ' must define public.edit_my_message(uuid, text).');
    const end = source.indexOf('$function$;', start);
    assert.notEqual(end, -1, filename + ' must terminate the edit function body.');
    return source.slice(start, end + '$function$;'.length);
}

test('message-edit migrations preserve the established table-returning RPC contract', () => {
    for (const filename of sources) {
        const definition = editFunctionDefinition(read(filename), filename);

        assert.match(
            definition,
            /RETURNS TABLE\s*\(\s*id uuid,\s*content text,\s*edited_at timestamptz\s*\)/i,
            filename + ' must preserve the established id/content/edited_at row shape'
        );
        assert.match(
            definition,
            /RETURN QUERY\s+UPDATE public\.messages AS message[\s\S]*?RETURNING message\.id, message\.content, message\.edited_at;/i,
            filename + ' must return the updated message row'
        );
        assert.doesNotMatch(
            definition,
            /RETURNS timestamptz/i,
            filename + ' must not change the existing function return type'
        );
    }
});

test('message-edit migrations never drop the existing RPC to evade a return-type conflict', () => {
    for (const filename of sources) {
        assert.doesNotMatch(
            read(filename),
            /DROP FUNCTION\s+(?:IF EXISTS\s+)?public\.edit_my_message/i,
            filename + ' must preserve the existing RPC identity and grants'
        );
    }
});
