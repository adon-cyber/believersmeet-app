// Global robust logout helper
window.logoutUser = async function(e) {
    if (e && typeof e.preventDefault === 'function') e.preventDefault();
    try {
        const client = window.sbClient || window.supabaseClient || window.supabase;
        if (client && client.auth) {
            await client.auth.signOut();
        }
    } catch (err) {
        console.error("Signout error:", err);
    }
    try {
        localStorage.clear();
        sessionStorage.clear();
    } catch (e) {}
    window.location.replace('login.html');
};

// Robust hash watcher that handles asynchronously rendered elements from Supabase
function handleUrlHashOnLoad() {
  if (!window.location.hash) return;
  
  const targetHash = window.location.hash; // e.g., "#messages-section"
  let attempts = 0;
  const maxAttempts = 25; // Try for up to 5 seconds while Supabase finishes loading
  
  const checkAndActivate = setInterval(() => {
    attempts++;
    const targetElement = document.querySelector(targetHash);
    
    if (targetElement) {
      clearInterval(checkAndActivate);
      
      // 1. Look for a tab trigger pointing to this element or its parent pane
      let tabTrigger = document.querySelector(`[data-bs-target="${targetHash}"], [href="${targetHash}"]`);
      
      if (!tabTrigger) {
        const parentPane = targetElement.closest('.tab-pane');
        if (parentPane) {
          tabTrigger = document.querySelector(`[data-bs-target="#${parentPane.id}"], [href="#${parentPane.id}"]`);
        }
      }

      // 2. Activate the Bootstrap tab if found
      if (tabTrigger) {
        if (typeof bootstrap !== 'undefined' && bootstrap.Tab) {
          bootstrap.Tab.getOrCreateInstance(tabTrigger).show();
        } else {
          tabTrigger.click();
        }
      }

      // 3. Scroll to the element and highlight it nicely
      setTimeout(() => {
        targetElement.scrollIntoView({ behavior: 'smooth', block: 'start' });
        targetElement.classList.add('border', 'border-primary', 'shadow-lg');
        setTimeout(() => {
          targetElement.classList.remove('border', 'border-primary', 'shadow-lg');
        }, 2000);
      }, 150);
      
    } else if (attempts >= maxAttempts) {
      clearInterval(checkAndActivate);
      console.warn(`Hash target element '${targetHash}' did not appear in DOM after multiple attempts.`);
    }
  }, 200); // Check every 200ms until the element renders
}

// Trigger on full page load and when the hash changes dynamically
window.addEventListener('load', handleUrlHashOnLoad);
window.addEventListener('hashchange', handleUrlHashOnLoad);

(async () => {
    // 1. Wait for Supabase to initialize
    let retries = 0;
    while (!window.sbClient && retries < 20) { 
        await new Promise(r => setTimeout(r, 100)); 
        retries++; 
    }
   if (!window.sbClient) {
    const currentPath = window.location.pathname.toLowerCase();

    const isGuestAccessiblePage =
        currentPath.endsWith('giving.html') ||
        currentPath.endsWith('public-church.html');

    console.warn("Supabase client initialization timed out.");

    if (isGuestAccessiblePage && document.body) {
        document.body.style.display = '';
    }

    return;
}

    // 2. Allow Supabase time to parse URL hash tokens from email links
    if (window.location.hash.includes('access_token')) {
        await new Promise(r => setTimeout(r, 500)); 
    }

    // 3. Identify current page
    const currentPath = window.location.pathname.toLowerCase();

    const isTrialPage = currentPath.includes('trial');
const isSubscriptionPage = currentPath.endsWith('subscriptions.html');
const isPublicPage =
    currentPath.endsWith('index.html') ||
    currentPath.endsWith('login.html') ||
    currentPath.endsWith('signup.html') ||
    currentPath.endsWith('giving.html') ||
    currentPath.endsWith('public-church.html') ||
    currentPath === '/' ||
    currentPath === '';

const isAuthEntryPage =
    currentPath.endsWith('index.html') ||
    currentPath.endsWith('login.html') ||
    currentPath.endsWith('signup.html') ||
    currentPath === '/' ||
    currentPath === '';
    // 4. Get Session Safely
    const { data: { session } } = await window.sbClient.auth.getSession();

    // 5. Strict Role-Based Routing Logic
    if (session) {
        // User IS logged in
        // Fetch user profile to determine if they are an admin
        const { data: profile } = await window.sbClient
            .from('profiles')
            .select('*')
            .eq('id', session.user.id)
            .maybeSingle();
            
        // Determine administrator routing from the canonical profile role.
        const profileRole = profile && typeof profile.role === 'string'
            ? profile.role.trim().toLowerCase()
            : '';

        // Platform Super Admin status must come from the database allowlist.
        let isPlatformAdmin = false;

        try {
            const { data: platformAdminResult, error: platformAdminError } =
                await window.sbClient.rpc('is_super_admin');

            if (platformAdminError) throw platformAdminError;
            isPlatformAdmin = platformAdminResult === true;
        } catch (err) {
            console.warn('Platform administrator check failed (failing closed):', err);
        }

        const profileIsActive = Boolean(profile)
            && profile.status === 'active'
            && profile.is_blocked !== true;

        // A signed-in session is not an authorization grant. Enforce the
        // canonical account status before routing any non-platform account.
        // The Super Admin RPC itself checks the allowlist and active/block state.
        if (!profileIsActive && !isPlatformAdmin) {
            console.warn('Inactive, blocked or unprovisioned profile cannot enter a BelieversMeet workspace.');
            try {
                await window.sbClient.auth.signOut();
            } catch (signOutError) {
                console.error('Could not clear the inactive account session:', signOutError);
            }
            window.location.replace('login.html?access=inactive');
            return;
        }

        const isAdmin = profileIsActive && (
            ['admin', 'church_admin'].includes(profileRole) ||
            isPlatformAdmin
        );
        // Finance is a separate, permission-gated workspace, not a Church Admin role.
        const isFinanceAccount = profileIsActive &&
            profileRole === 'finance' &&
            !isPlatformAdmin;
        const isLeadershipAccount = profileIsActive &&
            ['pastor', 'deacon'].includes(profileRole) &&
            !isPlatformAdmin;

        if (isAuthEntryPage) {
            // Route legacy Finance profiles to accounting. The accounting page
            // verifies active financial-role permissions through the database.
            if (isFinanceAccount) {
                window.location.replace('accounting.html');
                return;
            }

            if (isLeadershipAccount) {
                window.location.replace('leadership-inbox.html');
                return;
            }

            // Platform ownership, church billing and member routing are separate.
            if (isPlatformAdmin) {
                if (!currentPath.endsWith('super-admin.html')) {
                    window.location.replace('super-admin.html');
                    return;
                }
            } else if (isAdmin) {
                if (!profile.church_id) {
                    window.location.replace('register-church.html');
                    return;
                }

                try {
                    const { data: entitlementRows, error: entitlementError } =
                        await window.sbClient.rpc('get_my_subscription_entitlement');
                    if (entitlementError) throw entitlementError;

                    const entitlement = Array.isArray(entitlementRows)
                        ? entitlementRows[0]
                        : entitlementRows;
                    // A newly issued/past-due invoice should be shown on the next
                    // sign-in. Existing grace entitlement still protects direct
                    // access to the church workspace until its configured expiry.
                    const status = String(entitlement?.subscription_status || '').toLowerCase();
                    const billingRequired =
                        entitlement?.has_subscription_entitlement !== true ||
                        status === 'past_due';

                    const destination = billingRequired
                        ? 'subscriptions.html?access=expired'
                        : 'admin.html';
                    if (!currentPath.endsWith(billingRequired ? 'subscriptions.html' : 'admin.html')) {
                        window.location.replace(destination);
                        return;
                    }
                } catch (err) {
                    console.error('Church subscription entitlement could not be verified:', err);
                    window.location.replace('subscriptions.html?access=check');
                    return;
                }
            } else {
                window.location.replace('feed.html');
            }
        } else if (isAdmin && !isPlatformAdmin && profile?.church_id && !isSubscriptionPage) {
            // The billing page is the one permitted destination when a church
            // subscription is due, past due or no longer entitled.
            try {
                const { data: entitlementRows, error: entitlementError } =
                    await window.sbClient.rpc('get_my_subscription_entitlement');
                if (entitlementError) throw entitlementError;
                const entitlement = Array.isArray(entitlementRows)
                    ? entitlementRows[0]
                    : entitlementRows;
                // Keep the church workspace available while the server confirms
                // a valid trial, paid term or configured invoice grace period.
                if (entitlement?.has_subscription_entitlement !== true) {
                    window.location.replace('subscriptions.html?access=expired');
                    return;
                }
            } catch (err) {
                console.error('Church subscription entitlement could not be verified:', err);
                window.location.replace('subscriptions.html?access=check');
                return;
            }
        } else if (isTrialPage && !isAdmin) {
            window.location.replace('feed.html');
        }
    } else {
        // User is NOT logged in
        if (!isPublicPage && !isTrialPage) {
            window.location.replace('index.html');
        }
    }

    if (document.body) {
        document.body.style.display = '';
    }
})();
