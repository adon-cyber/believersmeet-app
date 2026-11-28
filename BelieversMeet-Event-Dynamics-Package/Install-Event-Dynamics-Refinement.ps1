[CmdletBinding()]
param(
    [string]$RepoRoot = (Get-Location).Path
)

$ErrorActionPreference = 'Stop'

function Invoke-GitChecked {
    param([string]$WorkingDirectory, [string[]]$Arguments)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'git'
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.Arguments = ($Arguments | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi
    [void]$process.Start()
    $stdout = $process.StandardOutput.ReadToEnd()
    $stderr = $process.StandardError.ReadToEnd()
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) {
        throw "Git command failed ($($Arguments -join ' ')): $stderr $stdout"
    }
    return $stdout.Trim()
}

function Replace-ExactlyOnce {
    param(
        [string]$Text,
        [string]$Pattern,
        [string]$Replacement,
        [string]$Description
    )
    $regex = [System.Text.RegularExpressions.Regex]::new(
        $Pattern,
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )
    $matches = $regex.Matches($Text)
    if ($matches.Count -ne 1) {
        throw "Expected exactly one match for '$Description'; found $($matches.Count). No files have been changed."
    }
    return $regex.Replace($Text, [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $Replacement }, 1)
}

$RepoRoot = [System.IO.Path]::GetFullPath($RepoRoot)
$eventsPath = Join-Path $RepoRoot 'events.html'
$migrationsDir = Join-Path $RepoRoot 'supabase\migrations'
$migrationSource = Join-Path $PSScriptRoot '20261128150000_secure_event_creation_rpc.sql'
$migrationTarget = Join-Path $migrationsDir '20261128150000_secure_event_creation_rpc.sql'

if (-not (Test-Path -LiteralPath $eventsPath -PathType Leaf)) { throw "events.html was not found under $RepoRoot" }
if (-not (Test-Path -LiteralPath $migrationsDir -PathType Container)) { throw "supabase\migrations was not found under $RepoRoot" }
if (-not (Test-Path -LiteralPath $migrationSource -PathType Leaf)) { throw "Migration candidate is missing beside this installer." }
if (Test-Path -LiteralPath $migrationTarget) { throw "Migration already exists: $migrationTarget. Review it manually; installer will not overwrite it." }

$branch = Invoke-GitChecked -WorkingDirectory $RepoRoot -Arguments @('branch', '--show-current')
if ($branch -ne 'staging') {
    throw "Safety stop: current Git branch is '$branch', not 'staging'. Switch to the Staging branch before running this installer."
}

$content = [System.IO.File]::ReadAllText($eventsPath)
$updated = $content

# Align the visible event-management UI with can_create_event()/can_manage_event().
$updated = Replace-ExactlyOnce $updated "if \(profile\.role === 'admin' \|\| profile\.role === 'super_admin'\) \{" "if (['admin', 'church_admin', 'super_admin'].includes(profile.role)) {" 'event admin UI role gate'
$updated = Replace-ExactlyOnce $updated "const isAdmin = \['admin', 'super_admin'\]\.includes\(currentUserProfile\?\.role\);" "const isAdmin = ['admin', 'church_admin', 'super_admin'].includes(currentUserProfile?.role);" 'event view permission role gate'

# Replace direct events-table INSERT with the server-authorised RPC.
$createEventReplacement = @'
async function handleCreateEvent(e) {
    e.preventDefault();

    if (!['admin', 'church_admin', 'super_admin'].includes(currentUserProfile?.role)) {
        alert('You are not authorised to host events.');
        return;
    }

    const form = document.getElementById('create-event-form');
    const submitButton = form?.querySelector('button[type="submit"]');
    const originalButtonText = submitButton?.textContent || 'Publish Event';
    let uploadedFilePath = null;

    if (submitButton) {
        submitButton.disabled = true;
        submitButton.textContent = 'Publishing...';
    }

    try {
        const title = document.getElementById('event-title').value.trim();
        const category = document.getElementById('event-category').value;
        const eventDateInput = document.getElementById('event-date').value;
        const location = document.getElementById('event-location').value.trim();
        const couponColor = document.getElementById('couponColor').value || '#2563eb';
        const description = document.getElementById('event-description').value.trim();
        const imageFile = document.getElementById('eventImageFile').files[0];

        if (!title || !eventDateInput || !location || !description) {
            throw new Error('Complete all required event fields before publishing.');
        }

        const eventDate = new Date(eventDateInput);
        if (Number.isNaN(eventDate.getTime())) {
            throw new Error('Enter a valid event date and time.');
        }

        let imageUrl = null;
        if (imageFile) {
            const safeFileName = imageFile.name.replace(/[^a-zA-Z0-9._-]/g, '_');
            uploadedFilePath = `events/${Date.now()}_${safeFileName}`;
            const { error: uploadError } = await window.sbClient.storage
                .from('events')
                .upload(uploadedFilePath, imageFile);
            if (uploadError) throw uploadError;

            const { data: urlData } = window.sbClient.storage
                .from('events')
                .getPublicUrl(uploadedFilePath);
            imageUrl = urlData?.publicUrl || null;
        }

        const { data: createdEventId, error } = await window.sbClient.rpc(
            'create_event_secure',
            {
                p_title: title,
                p_category: category,
                p_event_date: eventDate.toISOString(),
                p_location: location,
                p_description: description,
                p_coupon_color: couponColor,
                p_image_url: imageUrl
            }
        );

        if (error) throw error;
        if (!createdEventId) throw new Error('The server did not confirm event creation.');

        alert('Event published successfully!');
        closeEventModal();
        form.reset();
        await Promise.all([loadEvents(), loadAdminEventsDropdown()]);
    } catch (error) {
        console.error('Event creation failed:', error);
        if (uploadedFilePath) {
            try {
                await window.sbClient.storage.from('events').remove([uploadedFilePath]);
            } catch (cleanupError) {
                console.warn('Uploaded event image could not be cleaned up:', cleanupError);
            }
        }
        alert('Error creating event: ' + (error?.message || 'Unknown error'));
    } finally {
        if (submitButton) {
            submitButton.disabled = false;
            submitButton.textContent = originalButtonText;
        }
    }
}
'@
$updated = Replace-ExactlyOnce $updated 'async function handleCreateEvent\(e\)\s*\{.*?(?=\r?\n\s*function openEventModal\(\))' $createEventReplacement 'event creation handler'

# Correct the standalone roster/events toggle to use the real section IDs via switchPageView().
$toggleViewReplacement = @'
function toggleViewMode(mode) {
    const selector = document.getElementById('events-view-switcher');
    const selectedView = mode === 'roster' ? 'roster' : 'upcoming';
    const viewEventsBtn = document.getElementById('view-events-btn');
    const viewRosterBtn = document.getElementById('view-roster-btn');

    if (selector) selector.value = selectedView;
    if (typeof window.switchPageView === 'function') {
        window.switchPageView(selectedView);
    }

    if (selectedView === 'roster') {
        if (viewEventsBtn) viewEventsBtn.classList.remove('hidden');
        if (viewRosterBtn) viewRosterBtn.classList.add('hidden');
        loadVolunteerRoster();
    } else {
        if (viewEventsBtn) viewEventsBtn.classList.add('hidden');
        if (viewRosterBtn) viewRosterBtn.classList.remove('hidden');
    }
}
'@
$updated = Replace-ExactlyOnce $updated 'function toggleViewMode\(mode\)\s*\{.*?(?=\r?\n\s*async function fetchRosterData\(\))' $toggleViewReplacement 'volunteer roster view toggle'

# The database registration trigger closes registration at 00:00 UTC after the event's UTC calendar day.
$deadlineReplacement = @'
        const now = new Date();
        const upcoming = [];
        const past = [];

        enriched.forEach(evt => {
            const start = new Date(evt.event_date);
            const registrationDeadline = new Date(Date.UTC(
                start.getUTCFullYear(),
                start.getUTCMonth(),
                start.getUTCDate() + 1,
                0, 0, 0, 0
            ));

            const item = {
                ...evt,
                registration_deadline: registrationDeadline.toISOString(),
                is_ended: now >= registrationDeadline
            };

            if (item.is_ended) past.push(item);
            else upcoming.push(item);
        });
'@
$updated = Replace-ExactlyOnce $updated '        const now = new Date\(\);\s*const upcoming = \[\];\s*const past = \[\];\s*enriched\.forEach\(evt => \{.*?const item = \{ \.\.\.evt, is_ended: now > end \};\s*\n\s*if \(item\.is_ended\) past\.push\(item\);\s*else upcoming\.push\(item\);\s*\n\s*\}\);' $deadlineReplacement 'UTC event archive / registration cutoff alignment'

# Handle the boolean return from cancel_event_registration instead of showing false success.
$rsvpReplacement = @'
async function toggleRsvp(eventId) {
    const btn = document.getElementById(`rsvp-btn-${eventId}`);
    const evt = allEvents.find(e => e.id === eventId);

    if (!evt) {
        await loadEvents();
        return;
    }

    const { data: authData, error: authError } = await window.sbClient.auth.getUser();
    if (authError || !authData?.user) {
        alert('Please log in before registering.');
        return;
    }

    const isCancelling = Boolean(evt.is_user_registered);
    if (btn) {
        btn.disabled = true;
        btn.innerText = 'Please wait...';
    }

    try {
        const result = isCancelling
            ? await window.sbClient.rpc('cancel_event_registration', { p_event_id: eventId })
            : await window.sbClient.rpc('register_for_event', { p_event_id: eventId });

        if (result.error) throw result.error;

        if (isCancelling && result.data !== true) {
            throw new Error('No active registration was found to cancel. The event list has been refreshed.');
        }
        if (!isCancelling && !result.data) {
            throw new Error('The server did not confirm your registration.');
        }

        await loadEvents();
        showSuccessToast(
            isCancelling
                ? 'Successfully opted out of event.'
                : 'Successfully registered! An administrator must issue your coupon.'
        );
    } catch (error) {
        console.error('Registration update failed:', error);
        showSuccessToast(error.message || 'Registration update failed.', true);
        await loadEvents();
    } finally {
        if (btn) btn.disabled = false;
    }
}
'@
$updated = Replace-ExactlyOnce $updated 'async function toggleRsvp\(eventId\)\s*\{.*?(?=\r?\n\s*async function searchCoupon\(\))' $rsvpReplacement 'RSVP registration / cancellation handler'

# Postgres Changes is not enabled for these tables, and authenticated direct SELECT is deliberately denied.
# Use the existing privacy-filtered RPCs for periodic refresh instead of granting direct table access.
$pollingReplacement = @'
function initRealtimeSync() {
    if (!window.sbClient) return;

    if (window.__bmEventsRefreshTimer) {
        window.clearInterval(window.__bmEventsRefreshTimer);
    }

    let refreshInProgress = false;
    const refreshVisibleEvents = async () => {
        if (document.visibilityState === 'hidden' || refreshInProgress) return;
        refreshInProgress = true;
        try {
            await loadEvents();
            const adminSection = document.getElementById('section-admin');
            if (adminSection && !adminSection.classList.contains('hidden')) {
                await loadAdminEventsDropdown();
            }
        } finally {
            refreshInProgress = false;
        }
    };

    window.__bmEventsRefreshTimer = window.setInterval(refreshVisibleEvents, 45000);
    document.addEventListener('visibilitychange', () => {
        if (document.visibilityState === 'visible') refreshVisibleEvents();
    });
    window.addEventListener('focus', refreshVisibleEvents);
}
'@
$updated = Replace-ExactlyOnce $updated 'function initRealtimeSync\(\)\s*\{.*?(?=\r?\n\s*async function loadEvents\(\))' $pollingReplacement 'privacy-preserving event refresh'

if ($updated -eq $content) { throw 'No effective changes were produced. Installer stopped.' }

$backupRoot = Join-Path $RepoRoot 'BelieversMeet-Event-Dynamics-Backups'
$timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupDir = Join-Path $backupRoot "event-dynamics-$timestamp"
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
$backupPath = Join-Path $backupDir 'events.html.before-event-dynamics.bak'
Copy-Item -LiteralPath $eventsPath -Destination $backupPath -Force

$migrationCopied = $false
try {
    [System.IO.File]::WriteAllText($eventsPath, $updated, ([System.Text.UTF8Encoding]::new($false)))
    Copy-Item -LiteralPath $migrationSource -Destination $migrationTarget
    $migrationCopied = $true

    # Final guard checks: the page must call the RPC and no direct events INSERT may remain in the creation handler.
    $verify = [System.IO.File]::ReadAllText($eventsPath)
    if ([regex]::IsMatch($verify, "rpc\(\s*'create_event_secure'" ) -eq $false) {
        throw 'Post-install verification failed: secure event creation RPC call is missing.'
    }
    if ([regex]::IsMatch($verify, "from\('events'\)\.insert\(")) {
        throw 'Post-install verification failed: a direct events-table INSERT remains in the page.'
    }
} catch {
    Copy-Item -LiteralPath $backupPath -Destination $eventsPath -Force
    if ($migrationCopied -and (Test-Path -LiteralPath $migrationTarget)) {
        Remove-Item -LiteralPath $migrationTarget -Force
    }
    throw
}

Write-Host ''
Write-Host 'Event dynamics refinement installed successfully.' -ForegroundColor Green
Write-Host "Branch: $branch"
Write-Host 'Updated: events.html'
Write-Host "Added migration candidate: $migrationTarget"
Write-Host "Backup: $backupPath"
Write-Host ''
Write-Host 'NOT executed: SQL migration, commit, push, or deployment.' -ForegroundColor Yellow
Write-Host 'Review the SQL migration and apply it only to the BelieversMeet Staging database when ready.' -ForegroundColor Yellow
