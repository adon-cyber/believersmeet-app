/* Shared Church Admin branding actions for Settings and Profile pages. */
(function () {
    'use strict';

    const MAX_LOGO_BYTES = 2 * 1024 * 1024;
    const ALLOWED_LOGO_TYPES = new Set(['image/jpeg', 'image/png', 'image/webp']);

    async function getChurchAdminContext() {
        const client = window.sbClient || window.supabaseClient;
        if (!client?.auth) throw new Error('BelieversMeet could not initialize. Please refresh and try again.');

        const { data: authData, error: authError } = await client.auth.getUser();
        if (authError) throw authError;
        const user = authData?.user;
        if (!user) throw new Error('Please sign in again before changing the church logo.');

        const { data: profile, error: profileError } = await client
            .from('profiles')
            .select('id, church_id, role, status, is_blocked')
            .eq('id', user.id)
            .maybeSingle();
        if (profileError) throw profileError;

        if (
            !profile ||
            profile.role !== 'church_admin' ||
            profile.status !== 'active' ||
            profile.is_blocked === true ||
            !profile.church_id
        ) {
            throw new Error('Only an active Church Admin can update the church logo.');
        }

        return { client, user, profile };
    }

    async function uploadChurchLogo(file) {
        if (!(file instanceof File)) throw new Error('Choose a church logo image first.');
        if (!ALLOWED_LOGO_TYPES.has(file.type)) {
            throw new Error('Church logo must be a JPG, PNG or WebP image.');
        }
        if (file.size <= 0 || file.size > MAX_LOGO_BYTES) {
            throw new Error('Church logo must be no larger than 2 MB.');
        }

        const { client, user, profile } = await getChurchAdminContext();
        const extension = file.type === 'image/jpeg' ? 'jpg' : file.type === 'image/png' ? 'png' : 'webp';
        const randomSuffix = window.crypto?.randomUUID
            ? window.crypto.randomUUID().replace(/-/g, '').slice(0, 16)
            : String(Date.now());
        const objectPath = `${user.id}/church-logo-${Date.now()}-${randomSuffix}.${extension}`;

        const { error: uploadError } = await client.storage
            .from('avatars')
            .upload(objectPath, file, {
                upsert: false,
                contentType: file.type,
                cacheControl: '3600'
            });
        if (uploadError) throw uploadError;

        const { data: publicUrlData } = client.storage.from('avatars').getPublicUrl(objectPath);
        const publicUrl = publicUrlData?.publicUrl;
        if (!publicUrl || !/^https:\/\//i.test(publicUrl)) {
            await client.storage.from('avatars').remove([objectPath]);
            throw new Error('The uploaded logo URL could not be verified. Please try again.');
        }

        const { error: updateError } = await client.rpc('update_my_church_logo', {
            p_logo_url: publicUrl
        });
        if (updateError) {
            await client.storage.from('avatars').remove([objectPath]);
            throw updateError;
        }

        window.BelieversMeetChurchBranding?.refresh?.(profile.church_id);
        return { publicUrl, churchId: profile.church_id };
    }

    window.BelieversMeetChurchProfile = {
        getChurchAdminContext,
        uploadChurchLogo
    };
})();
