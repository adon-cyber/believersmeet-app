#requires -Version 5.1
<#
.SYNOPSIS
    Create a local, read-only PostgreSQL custom-format snapshot of the
    BelieversMeet Staging application schemas.

.DESCRIPTION
    Exports public, private, and supabase_migrations from the Staging project.
    It does not change the database. It deliberately does not dump Supabase
    managed auth/storage schemas or Storage object files.

    The archive can support application-schema recovery/review, but it is not
    a complete Supabase project backup. See the matching runbook before use.
#>

[CmdletBinding()]
param(
    [string]$OutputRoot = (Join-Path (Get-Location).Path 'backups\staging-manual')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$databaseUrl = $null
$dbPassword = $null
$secureUri = $null
$pointer = [IntPtr]::Zero
$previousPgPassword = $env:PGPASSWORD
$previousPgSslMode = $env:PGSSLMODE
$previousPgConnectTimeout = $env:PGCONNECT_TIMEOUT

try {
    $pgDump = Get-Command pg_dump -ErrorAction SilentlyContinue
    $pgRestore = Get-Command pg_restore -ErrorAction SilentlyContinue

    if (-not $pgDump -or -not $pgRestore) {
        throw 'PostgreSQL command-line tools are missing. Install PostgreSQL 17 client tools and ensure pg_dump.exe and pg_restore.exe are on PATH. Docker is not required for this helper.'
    }

    $versionText = (& $pgDump.Source --version 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $versionText -notmatch 'PostgreSQL\)\s+(\d+)') {
        throw 'Could not determine the pg_dump version.'
    }
    $clientMajor = [int]$Matches[1]
    if ($clientMajor -lt 17) {
        throw "PostgreSQL 17 or newer pg_dump is required for the Staging PostgreSQL 17.11 server. Detected: $versionText"
    }

    $restoreVersionText = (& $pgRestore.Source --version 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or $restoreVersionText -notmatch 'PostgreSQL\)\s+(\d+)') {
        throw 'Could not determine the pg_restore version.'
    }
    $restoreMajor = [int]$Matches[1]
    if ($restoreMajor -lt 17) {
        throw "PostgreSQL 17 or newer pg_restore is required to inspect the Staging archive. Detected: $restoreVersionText"
    }

    $secureUri = Read-Host -Prompt 'Paste the Staging Session Pooler connection URI (input is hidden)' -AsSecureString
    if ($null -eq $secureUri -or $secureUri.Length -eq 0) {
        throw 'No connection URI was supplied.'
    }

    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureUri)
    $databaseUrl = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)

    if ([string]::IsNullOrWhiteSpace($databaseUrl)) {
        throw 'The connection URI is empty.'
    }
    try {
        $uri = [System.Uri]$databaseUrl
    }
    catch {
        throw 'The supplied value is not a valid PostgreSQL connection URI.'
    }

    if ($uri.Scheme -notin @('postgres', 'postgresql')) {
        throw 'The connection URI must use the postgres:// or postgresql:// scheme.'
    }

    $userInfo = [System.Uri]::UnescapeDataString($uri.UserInfo)
    $credentialParts = $userInfo.Split([char[]]@(':'), 2)
    if ($credentialParts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($credentialParts[0]) -or [string]::IsNullOrEmpty($credentialParts[1])) {
        throw 'The connection URI must contain a database username and password.'
    }

    $dbUser = $credentialParts[0]
    $dbPassword = $credentialParts[1]
    $dbName = $uri.AbsolutePath.TrimStart('/')
    if ([string]::IsNullOrWhiteSpace($dbName)) {
        $dbName = 'postgres'
    }

    $dbPort = $uri.Port
    if ($dbPort -lt 1) {
        $dbPort = 5432
    }

    # Match the project identity using the actual endpoint fields, not a
    # substring anywhere in the URI (which could be the password/query).
    $expectedProjectRef = 'namosoubpvwbspuczzqj'
    $expectedDirectHost = 'db.' + $expectedProjectRef + '.supabase.co'
    $expectedPoolerUser = 'postgres.' + $expectedProjectRef
    $isStagingDirect = $uri.Host -eq $expectedDirectHost -and $dbUser -eq 'postgres'
    $isStagingSessionPooler = $uri.Host -match '^[a-z0-9-]+[.]pooler[.]supabase[.]com$' -and $dbUser -eq $expectedPoolerUser

    if (-not ($isStagingDirect -or $isStagingSessionPooler)) {
        throw 'The connection host/user pair is not a recognized BelieversMeet-Staging direct or Session Pooler endpoint. Refusing to continue.'
    }
    if ($dbName -ne 'postgres') {
        throw 'The connection URI must target the postgres database. Refusing to continue.'
    }
    if ($dbPort -ne 5432) {
        throw 'Only the PostgreSQL direct or Session Pooler port 5432 is accepted. Refusing to continue.'
    }
    if (-not (Test-Path -LiteralPath $OutputRoot)) {
        New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    }

    $timestamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
    $runDirectory = Join-Path $OutputRoot ("staging-" + $timestamp)
    $suffix = 0
    while (Test-Path -LiteralPath $runDirectory) {
        $suffix++
        $runDirectory = Join-Path $OutputRoot ("staging-" + $timestamp + "-" + $suffix)
    }
    New-Item -ItemType Directory -Path $runDirectory | Out-Null

    # Restrict this backup directory to the current Windows user.
    $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    if (-not (Test-Path -LiteralPath $icacls)) {
        throw 'icacls.exe was not found; cannot set the local backup directory permissions.'
    }
    $grant = $account + ':(OI)(CI)F'
    & $icacls $runDirectory '/inheritance:r' '/grant:r' $grant | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not restrict the backup directory permissions to the current Windows user.'
    }

    $dumpPath = Join-Path $runDirectory 'believersmeet-staging-application.dump'
    $tocPath = Join-Path $runDirectory 'archive-contents.txt'
    $manifestPath = Join-Path $runDirectory 'manifest.txt'
    $hashPath = Join-Path $runDirectory 'sha256.txt'

    # Keep credentials out of the pg_dump command line and console output.
    $env:PGPASSWORD = $dbPassword
    $env:PGSSLMODE = 'require'
    $env:PGCONNECT_TIMEOUT = '20'

    $dumpArguments = @(
        '--host', $uri.Host,
        '--port', [string]$dbPort,
        '--username', $dbUser,
        '--dbname', $dbName,
        '--no-password',
        '--format=custom',
        '--no-owner',
        '--schema=public',
        '--schema=private',
        '--schema=supabase_migrations',
        '--file', $dumpPath
    )

    Write-Host 'Creating a read-only application-schema-and-data snapshot from BelieversMeet-Staging...'
    Write-Host ("pg_dump client: " + $versionText)
    Write-Host ("pg_restore client: " + $restoreVersionText)
    Write-Host ("Target project: namosoubpvwbspuczzqj")
    Write-Host 'Included schemas: public, private, supabase_migrations'
    & $pgDump.Source @dumpArguments
    if ($LASTEXITCODE -ne 0) {
        throw "pg_dump failed with exit code $LASTEXITCODE."
    }

    if (-not (Test-Path -LiteralPath $dumpPath)) {
        throw 'pg_dump reported success but the output archive was not created.'
    }

    $dumpFile = Get-Item -LiteralPath $dumpPath
    if ($dumpFile.Length -lt 1024) {
        throw "The archive is unexpectedly small ($($dumpFile.Length) bytes)."
    }

    Write-Host 'Checking the archive table of contents...'
    $toc = & $pgRestore.Source '--list' $dumpPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "pg_restore --list failed with exit code $LASTEXITCODE."
    }
    $toc | Set-Content -LiteralPath $tocPath -Encoding UTF8

    $hash = (Get-FileHash -LiteralPath $dumpPath -Algorithm SHA256).Hash
    $manifest = @(
        'ProjectName=BelieversMeet-Staging'
        'ProjectRef=namosoubpvwbspuczzqj'
        ('CreatedAtUtc=' + (Get-Date).ToUniversalTime().ToString('o'))
        ('PgDumpClient=' + $versionText)
        ('PgRestoreClient=' + $restoreVersionText)
        ('ConnectionHost=' + $uri.Host)
        ('ConnectionPort=' + $dbPort)
        'IncludedSchemas=public,private,supabase_migrations'
        'Format=PostgreSQL custom archive'
        'IncludedContent=Selected schema definitions and table data'
        'ArchiveTocVerified=True'
        'RestoreDrillCompleted=False'
        'NotIncluded=Supabase-managed auth/storage schemas, auth user records, Storage object files, project settings, secrets, and Edge Functions'
        'Security=Local directory ACL restricted to the current Windows user; keep the output on an encrypted drive and do not commit or upload it'
        ('ArchiveBytes=' + $dumpFile.Length)
        ('SHA256=' + $hash)
    )
    $manifest | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    ($hash + '  ' + [System.IO.Path]::GetFileName($dumpPath)) | Set-Content -LiteralPath $hashPath -Encoding ASCII

    Write-Host ''
    Write-Host 'APPLICATION SCHEMA + DATA SNAPSHOT CREATED AND ARCHIVE TOC VERIFIED.'
    Write-Host ("Local output: " + $runDirectory)
    Write-Host 'This is not a full Supabase project backup and has not been restored to a separate database.'
}
finally {
    $env:PGPASSWORD = $previousPgPassword
    $env:PGSSLMODE = $previousPgSslMode
    $env:PGCONNECT_TIMEOUT = $previousPgConnectTimeout
    $databaseUrl = $null
    $dbPassword = $null
    if ($null -ne $secureUri) {
        $secureUri.Dispose()
    }
    if ($pointer -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}
 -and $dbUser -eq $expectedPoolerUser

    if (-not ($isStagingDirect -or $isStagingSessionPooler)) {
        throw 'The connection host/user pair is not a recognized BelieversMeet-Staging direct or Session Pooler endpoint. Refusing to continue.'
    }
    if ($dbName -ne 'postgres') {
        throw 'The connection URI must target the postgres database. Refusing to continue.'
    }
    if ($dbPort -ne 5432) {
        throw 'Only the PostgreSQL direct or Session Pooler port 5432 is accepted. Refusing to continue.'
    }

    if (-not (Test-Path -LiteralPath $OutputRoot)) {
        New-Item -ItemType Directory -Path $OutputRoot -Force | Out-Null
    }

    $timestamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
    $runDirectory = Join-Path $OutputRoot ("staging-" + $timestamp)
    $suffix = 0
    while (Test-Path -LiteralPath $runDirectory) {
        $suffix++
        $runDirectory = Join-Path $OutputRoot ("staging-" + $timestamp + "-" + $suffix)
    }
    New-Item -ItemType Directory -Path $runDirectory | Out-Null

    # Restrict this backup directory to the current Windows user.
    $account = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    if (-not (Test-Path -LiteralPath $icacls)) {
        throw 'icacls.exe was not found; cannot set the local backup directory permissions.'
    }
    $grant = $account + ':(OI)(CI)F'
    & $icacls $runDirectory '/inheritance:r' '/grant:r' $grant | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'Could not restrict the backup directory permissions to the current Windows user.'
    }

    $dumpPath = Join-Path $runDirectory 'believersmeet-staging-application.dump'
    $tocPath = Join-Path $runDirectory 'archive-contents.txt'
    $manifestPath = Join-Path $runDirectory 'manifest.txt'
    $hashPath = Join-Path $runDirectory 'sha256.txt'

    # Keep credentials out of the pg_dump command line and console output.
    $env:PGPASSWORD = $dbPassword
    $env:PGSSLMODE = 'require'
    $env:PGCONNECT_TIMEOUT = '20'

    $dumpArguments = @(
        '--host', $uri.Host,
        '--port', [string]$dbPort,
        '--username', $dbUser,
        '--dbname', $dbName,
        '--no-password',
        '--format=custom',
        '--no-owner',
        '--schema=public',
        '--schema=private',
        '--schema=supabase_migrations',
        '--file', $dumpPath
    )

    Write-Host 'Creating a read-only application-schema-and-data snapshot from BelieversMeet-Staging...'
    Write-Host ("pg_dump client: " + $versionText)
    Write-Host ("pg_restore client: " + $restoreVersionText)
    Write-Host ("Target project: namosoubpvwbspuczzqj")
    Write-Host 'Included schemas: public, private, supabase_migrations'
    & $pgDump.Source @dumpArguments
    if ($LASTEXITCODE -ne 0) {
        throw "pg_dump failed with exit code $LASTEXITCODE."
    }

    if (-not (Test-Path -LiteralPath $dumpPath)) {
        throw 'pg_dump reported success but the output archive was not created.'
    }

    $dumpFile = Get-Item -LiteralPath $dumpPath
    if ($dumpFile.Length -lt 1024) {
        throw "The archive is unexpectedly small ($($dumpFile.Length) bytes)."
    }

    Write-Host 'Checking the archive table of contents...'
    $toc = & $pgRestore.Source '--list' $dumpPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "pg_restore --list failed with exit code $LASTEXITCODE."
    }
    $toc | Set-Content -LiteralPath $tocPath -Encoding UTF8

    $hash = (Get-FileHash -LiteralPath $dumpPath -Algorithm SHA256).Hash
    $manifest = @(
        'ProjectName=BelieversMeet-Staging'
        'ProjectRef=namosoubpvwbspuczzqj'
        ('CreatedAtUtc=' + (Get-Date).ToUniversalTime().ToString('o'))
        ('PgDumpClient=' + $versionText)
        ('PgRestoreClient=' + $restoreVersionText)
        ('ConnectionHost=' + $uri.Host)
        ('ConnectionPort=' + $dbPort)
        'IncludedSchemas=public,private,supabase_migrations'
        'Format=PostgreSQL custom archive'
        'IncludedContent=Selected schema definitions and table data'
        'ArchiveTocVerified=True'
        'RestoreDrillCompleted=False'
        'NotIncluded=Supabase-managed auth/storage schemas, auth user records, Storage object files, project settings, secrets, and Edge Functions'
        'Security=Local directory ACL restricted to the current Windows user; keep the output on an encrypted drive and do not commit or upload it'
        ('ArchiveBytes=' + $dumpFile.Length)
        ('SHA256=' + $hash)
    )
    $manifest | Set-Content -LiteralPath $manifestPath -Encoding UTF8
    ($hash + '  ' + [System.IO.Path]::GetFileName($dumpPath)) | Set-Content -LiteralPath $hashPath -Encoding ASCII

    Write-Host ''
    Write-Host 'APPLICATION SCHEMA + DATA SNAPSHOT CREATED AND ARCHIVE TOC VERIFIED.'
    Write-Host ("Local output: " + $runDirectory)
    Write-Host 'This is not a full Supabase project backup and has not been restored to a separate database.'
}
finally {
    $env:PGPASSWORD = $previousPgPassword
    $env:PGSSLMODE = $previousPgSslMode
    $env:PGCONNECT_TIMEOUT = $previousPgConnectTimeout
    $databaseUrl = $null
    $dbPassword = $null
    if ($null -ne $secureUri) {
        $secureUri.Dispose()
    }
    if ($pointer -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }
}
