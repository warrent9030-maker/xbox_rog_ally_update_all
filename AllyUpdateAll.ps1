<#
.SYNOPSIS
    AllyUpdateAll - one run that updates a ROG Xbox Ally (RC73YA) in all three places:
    Windows Update, Microsoft Store apps (via winget), and ASUS BIOS/firmware checks.

.DESCRIPTION
    Built because the ROG Xbox Ally splits its updates across Windows Update,
    the Microsoft Store and Armoury Crate SE, and no existing tool covers all three.

    What it does, in order:
      1. Windows Update - searches, downloads and installs everything pending,
         including optional driver and firmware updates offered by Windows.
         Updates install one at a time, and the download and install waits
         log progress lines as they go, so a long step never looks hung.
      2. Store and app updates - runs winget upgrade --all, which covers the
         Microsoft Store apps (Xbox app, Game Bar, Armoury Crate itself) plus
         any other winget-managed apps.
      3. ASUS BIOS check - reads the installed BIOS version, checks ASUS's
         support service for this model, and if a newer BIOS exists, downloads the
         official "BIOS Update for Windows" package. It will NOT run a BIOS
         update silently: it asks first, and refuses unless the Ally is plugged
         into AC power and the package passes SHA-256 and Authenticode checks.
      4. Opens Armoury Crate SE at the end for anything only it can deliver
         (for example MCU firmware), so there is one last place to glance at
         instead of three to remember.

    Run -ReportOnly first if you just want to see what is pending.

.PARAMETER ReportOnly
    Only report what would be updated. Downloads and installs nothing.
    The very first run is always report only (a marker file in the log folder
    records that it has happened); use -ForceFull to skip that safety run.

.PARAMETER ForceFull
    Skip the automatic report-only first run and update everything now.

.PARAMETER AutoFirmware
    Skip the confirmation prompt before running a downloaded ASUS BIOS package.
    AC power and verification checks are still required. Not recommended.

.PARAMETER NonInteractive
    Never ask a typed question. Used by the GUI, which runs this script in a
    hidden window: a Read-Host prompt there would hang forever, unseen.
    Anything that would have prompted is logged and skipped instead.

.NOTES
    Author: Warren Taylor with Muse
    Model : ROG Xbox Ally (2025) RC73YA. The ASUS URLs and $ModelTag below are
            for this model; change them if you adapt this for another Ally.
    Needs : Windows 11, PowerShell 5.1 or later, winget (App Installer).
    Run as administrator - the script re-launches itself elevated if needed.
#>

[CmdletBinding()]
param(
    [switch]$ReportOnly,
    [switch]$AutoFirmware,
    [switch]$ForceFull,
    [switch]$NonInteractive,
    [switch]$SkipSelfUpdate,
    [switch]$Relaunched
)

$ErrorActionPreference = 'Stop'

# ------------------------------------------------------------- version ------
$ScriptVersion = '1.3.3'
$UpdateRepo    = 'warrent9030-maker/xbox_rog_ally_update_all'
$UpdateBranch  = 'main'
$UpdateApiUrl  = "https://api.github.com/repos/$UpdateRepo/commits/$UpdateBranch"
$UpdateRawBase = "https://raw.githubusercontent.com/$UpdateRepo"
# Install-AllyUpdateAll.ps1 is intentionally excluded: it is only used once
# to install the app and is never copied into the install folder.
$UpdateFiles   = @('AllyUpdateAll.ps1', 'AllyUpdateAll-Gui.ps1')

# ---------------------------------------------------------------- config ----
$ModelName   = 'ROG Xbox Ally (RC73YA)'
$ModelTag    = 'RC73YA'
$AsusBiosUrl = 'https://rog.asus.com/gaming-handhelds/rog-ally/rog-xbox-ally-2025/helpdesk_bios/'
# The support page is a script-driven app: its BIOS list is not in the page
# HTML, it is loaded from ASUS's support API below (the same call the page
# itself makes). The numbers in the API address are this model's entries in
# that API, read from the support page's own data; if you adapt this script
# for another Ally, change them together with the three lines above.
$AsusBiosApiUrl   = 'https://rog.asus.com/support/webapi/ProductV2/GetPDBIOS?website=global&model=ROG-XBOX-Ally-2025&pdid=34099&m1id=32331&cpu=&LevelTagId=239545'
$AsusDownloadHost = 'dlcdnets.asus.com'
$WorkFolder       = Join-Path $env:USERPROFILE 'Downloads\AllyUpdateAll'
$LogFile          = Join-Path $WorkFolder ("AllyUpdateAll-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

# ------------------------------------------------------------ elevation -----
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Re-launching as administrator...'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($ReportOnly)     { $argList += '-ReportOnly' }
    if ($AutoFirmware)   { $argList += '-AutoFirmware' }
    if ($ForceFull)      { $argList += '-ForceFull' }
    if ($NonInteractive) { $argList += '-NonInteractive' }
    if ($SkipSelfUpdate) { $argList += '-SkipSelfUpdate' }
    if ($Relaunched)     { $argList += '-Relaunched' }
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList $argList | Out-Null
        exit 0
    }
    catch {
        Write-Host ("Administrator launch was cancelled or failed: {0}" -f $_.Exception.Message) -ForegroundColor Red
        exit 1
    }
}

New-Item -ItemType Directory -Force -Path $WorkFolder | Out-Null

function Write-Log {
    param([string]$Message, [string]$Colour = 'Gray')
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    Write-Host $line -ForegroundColor $Colour
    try {
        Add-Content -Path $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        # Do not abort an active update run just because a viewer or AV briefly
        # locked the log file.
    }
}

function Write-Section {
    param([string]$Title)
    Write-Log ''
    Write-Log ('=' * 70) 'Cyan'
    Write-Log $Title 'Cyan'
    Write-Log ('=' * 70) 'Cyan'
}

function Format-ConsoleLine {
    # Strips ANSI escape sequences and keeps only the final carriage-return
    # frame from progress bars/spinners so streamed winget output stays clean.
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $clean = [regex]::Replace($Text, '\x1B\[[0-?]*[ -/]*[@-~]', '')
    if ($clean.Contains("`r")) {
        $segments = $clean.Split("`r")
        $picked = ''
        for ($i = $segments.Count - 1; $i -ge 0; $i--) {
            if ($segments[$i].Trim().Length -gt 0) {
                $picked = $segments[$i]
                break
            }
        }
        $clean = $picked
    }
    return $clean
}

# ------------------------------------- Windows Update async helpers -------
# The synchronous WU calls (Download(), Install()) can block for many
# minutes without producing a single log line, which looks exactly like a
# hang. The helpers below start the same operations through the WU Agent's
# Begin* calls instead: those return straight away with a job object, so
# this thread can poll the job and log a "Still ..." line every couple of
# minutes while the work goes on in the background. Because the lines are
# still written by this thread through Write-Log, log lines can never
# interleave. If a Begin* call is refused for any reason, the helper falls
# back to the synchronous call, which behaves exactly as before.
#
# Per the WUA COM contract, IDownloadJob / IInstallationJob do NOT expose
# GetResult(); completed jobs must be finalized via EndDownload($job) and
# EndInstall($job) on the downloader / installer object.

function Invoke-WuDownload {
    # Downloads whatever is in the downloader's Updates collection and returns
    # the IDownloadResult object.
    param($Downloader, [int]$TimeoutMinutes = 30)

    $job = $null
    try { $job = $Downloader.BeginDownload($null, $null, $null) } catch { $job = $null }
    if (-not $job) {
        return $Downloader.Download()
    }
    $completed = $false
    try {
        $started = Get-Date
        $lastBeat = Get-Date
        while (-not $job.IsCompleted) {
            Start-Sleep -Seconds 10
            $elapsed = (Get-Date) - $started
            if ($elapsed.TotalMinutes -ge $TimeoutMinutes) {
                try { $job.RequestAbort() } catch { }
                throw "Windows Update download timed out after $TimeoutMinutes minutes."
            }
            if (((Get-Date) - $lastBeat).TotalSeconds -ge 120) {
                $mins = [int]$elapsed.TotalMinutes
                $pct = -1
                try { $pct = [int]$job.GetProgress().PercentComplete } catch { $pct = -1 }
                if ($pct -ge 0) {
                    Write-Log ("Still downloading... ({0} min elapsed, {1}% complete)" -f $mins, $pct)
                }
                else {
                    Write-Log ("Still downloading... ({0} min elapsed)" -f $mins)
                }
                $lastBeat = Get-Date
            }
        }
        $completed = $true
        return $Downloader.EndDownload($job)
    }
    finally {
        if ($completed -or $job) {
            try { $job.CleanUp() } catch { }
        }
    }
}

function Install-OneWuUpdate {
    # Installs whatever is in the installer's Updates collection (the
    # caller puts exactly one update in it) and returns the IInstallationResult
    # object, the same type the synchronous Install() returns.
    param($Installer, [int]$Number, [int]$Total, [int]$TimeoutMinutes = 45)

    $job = $null
    try { $job = $Installer.BeginInstall($null, $null, $null) } catch { $job = $null }
    if (-not $job) {
        return $Installer.Install()
    }
    try {
        $started = Get-Date
        $lastBeat = Get-Date
        while (-not $job.IsCompleted) {
            Start-Sleep -Seconds 10
            $elapsed = (Get-Date) - $started
            if ($elapsed.TotalMinutes -ge $TimeoutMinutes) {
                try { $job.RequestAbort() } catch { }
                throw "Installing update $Number of $Total timed out after $TimeoutMinutes minutes."
            }
            if (((Get-Date) - $lastBeat).TotalSeconds -ge 120) {
                $mins = [int]$elapsed.TotalMinutes
                Write-Log ("Still installing update {0} of {1}... ({2} min elapsed)" -f $Number, $Total, $mins)
                $lastBeat = Get-Date
            }
        }
        return $Installer.EndInstall($job)
    }
    finally {
        try { $job.CleanUp() } catch { }
    }
}

$rebootNeeded = $false
$rebootPreExisting = $false
$failCount = 0
$wuSearchOk = $false

# A restart can already be pending before this run installs anything,
# left over from updates Windows or another installer applied earlier.
# Windows records that in two servicing registry keys; reading them is
# all this does. The check runs now, before this run changes anything,
# so the end of the run can tell "this run needs a restart" apart from
# "a restart was already owed". The PendingFileRenameOperations value is
# deliberately not used: too many unrelated installers set it, so it
# cries wolf.
try {
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $rebootPreExisting = $true }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $rebootPreExisting = $true }
}
catch { $rebootPreExisting = $false }

Write-Section "AllyUpdateAll v$ScriptVersion - $ModelName"
Write-Log "Log file: $LogFile"

# First ever run is report only, so you can see what it finds before it
# changes anything. The marker file lives with the logs.
$firstRunMarker = Join-Path $WorkFolder '.first-run-done'
$forcedReport = $false
if (-not $ForceFull -and -not $ReportOnly -and -not (Test-Path $firstRunMarker)) {
    $ReportOnly = $true
    $forcedReport = $true
    Write-Log 'This is the first run, so it is REPORT ONLY: nothing will be downloaded or installed.' 'Yellow'
    Write-Log 'Run it again afterwards for the real update run (or use -ForceFull to skip this safety run).' 'Yellow'
}
if ($ReportOnly -and -not $forcedReport) { Write-Log 'REPORT ONLY mode: nothing will be downloaded or installed.' 'Yellow' }
if ($rebootPreExisting) { Write-Log 'A restart was already pending before this run started (left over from earlier updates).' 'Yellow' }

# ------------------------------------------------- self-update from GitHub -
# Report-only runs skip self-update entirely: "changes nothing" means nothing.
# Full runs resolve the current commit SHA first, then fetch update-manifest.json
# and every script from that exact immutable commit so CDN caching cannot mix
# files from different versions. Every downloaded file must match the SHA-256
# listed in update-manifest.json (fail-closed) before anything is overwritten.
if ($ReportOnly) {
    Write-Log 'Report only: skipping the self-update check.'
}
elseif (-not $SkipSelfUpdate -and -not $Relaunched) {
    $stageDir = Join-Path $WorkFolder 'self-update'
    $remoteVersionText = $null
    $expectedHashes = @{}
    try {
        Write-Log "Checking GitHub for a newer AllyUpdateAll (this version: $ScriptVersion)..."
        $apiHeaders = @{
            'Accept'     = 'application/vnd.github+json'
            'User-Agent' = "AllyUpdateAll/$ScriptVersion"
        }
        $commitInfo = Invoke-RestMethod -Uri $UpdateApiUrl -Headers $apiHeaders -TimeoutSec 15
        $commitSha = [string]$commitInfo.sha
        if ($commitSha -notmatch '^[0-9a-f]{40}$') {
            throw 'GitHub did not return a valid commit SHA.'
        }

        $pinnedBase = "$UpdateRawBase/$commitSha"
        $manifestRaw = (Invoke-WebRequest -Uri "$pinnedBase/update-manifest.json" -UseBasicParsing -TimeoutSec 15).Content
        $manifestText = ([string]$manifestRaw).TrimStart([char]0xFEFF).Trim()
        $manifest = $manifestText | ConvertFrom-Json
        $candidateVer = [string]$manifest.version
        if ($candidateVer -notmatch '^\d+\.\d+\.\d+(\.\d+)?$') {
            throw "Manifest version '$candidateVer' is not valid."
        }

        if ([version]$candidateVer -gt [version]$ScriptVersion) {
            Write-Log ("AllyUpdateAll {0} is available. Downloading it..." -f $candidateVer) 'Yellow'
            if (Test-Path $stageDir) { Remove-Item -Path $stageDir -Recurse -Force }
            New-Item -ItemType Directory -Force -Path $stageDir | Out-Null

            foreach ($fileName in $UpdateFiles) {
                $fileEntry = $manifest.files.$fileName
                $expectedHash = if ($fileEntry) { [string]$fileEntry.sha256 } else { '' }
                if ($expectedHash -notmatch '^[0-9a-fA-F]{64}$') {
                    throw "Manifest is missing a valid SHA-256 hash for $fileName."
                }
                $stagedFile = Join-Path $stageDir $fileName
                Invoke-WebRequest -Uri "$pinnedBase/$fileName" -OutFile $stagedFile -UseBasicParsing -TimeoutSec 60
                if (-not (Test-Path $stagedFile) -or (Get-Item $stagedFile).Length -eq 0) {
                    throw "Downloaded $fileName is missing or empty."
                }
                $actualHash = (Get-FileHash -Path $stagedFile -Algorithm SHA256).Hash
                if ($actualHash -ne $expectedHash) {
                    throw "SHA-256 mismatch for $fileName (expected $expectedHash, got $actualHash)."
                }
                $expectedHashes[$fileName] = $expectedHash
            }
            $remoteVersionText = $candidateVer
        }
        else {
            Write-Log 'AllyUpdateAll is up to date.' 'Green'
        }
    }
    catch {
        Write-Log ("Self-update check or download failed ({0}). Carrying on with version {1}." -f $_.Exception.Message, $ScriptVersion) 'Yellow'
        $remoteVersionText = $null
    }

    if ($remoteVersionText) {
        # Replace all scripts as a set, verifying each destination copy by
        # SHA-256. Track backed-up and newly created files separately so a
        # partial failure rolls back cleanly without leaving stray files.
        $backedUpFiles = @()
        $createdFiles = @()
        try {
            foreach ($fileName in $UpdateFiles) {
                $staged = Join-Path $stageDir $fileName
                $dest = Join-Path $PSScriptRoot $fileName
                if (Test-Path $dest) {
                    Copy-Item $dest "$dest.bak" -Force
                    $backedUpFiles += $dest
                }
                else {
                    $createdFiles += $dest
                }
                Copy-Item $staged $dest -Force
                $destHash = (Get-FileHash -Path $dest -Algorithm SHA256).Hash
                if ($destHash -ne $expectedHashes[$fileName]) {
                    throw "Copied $fileName failed SHA-256 verification."
                }
            }
            Write-Log ("Updated to {0}. Backups of the old files are saved as .bak next to them." -f $remoteVersionText) 'Green'

            if ($NonInteractive) {
                # The GUI launched us hidden with output redirected, so a
                # relaunch would lose the log stream. The new files are in
                # place and take effect from the next run; carry on with the
                # version already loaded for this run.
                Write-Log 'The new version takes effect from the next run.' 'Yellow'
            }
            else {
                Write-Log 'Restarting with the new version...'
                $relaunchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Relaunched')
                if ($AutoFirmware) { $relaunchArgs += '-AutoFirmware' }
                if ($ForceFull)    { $relaunchArgs += '-ForceFull' }
                $relaunchProc = Start-Process powershell.exe -ArgumentList $relaunchArgs -Wait -PassThru
                if ($null -ne $relaunchProc.ExitCode) { exit $relaunchProc.ExitCode }
                exit 0
            }
        }
        catch {
            Write-Log ("Self-update failed partway ({0}). Rolling back to version {1}." -f $_.Exception.Message, $ScriptVersion) 'Red'
            foreach ($dest in $backedUpFiles) {
                if (Test-Path "$dest.bak") { Copy-Item "$dest.bak" $dest -Force }
            }
            foreach ($dest in $createdFiles) {
                if (Test-Path $dest) { Remove-Item $dest -Force -ErrorAction SilentlyContinue }
            }
            Write-Log 'Rolled back. Carrying on with the previous version.' 'Yellow'
        }
    }
}

# ------------------------------------------- step 1: Windows Update -------
Write-Section 'Step 1 of 4: Windows Update (OS, drivers, firmware offered by Windows)'

try {
    $wuSession  = New-Object -ComObject Microsoft.Update.Session
    $wuSearcher = $wuSession.CreateUpdateSearcher()
    Write-Log 'Searching Windows Update...'
    $searchResult = $wuSearcher.Search('IsInstalled=0 and IsHidden=0')
    $wuSearchOk = $true
    $updates = $searchResult.Updates

    if ($updates.Count -eq 0) {
        Write-Log 'Windows Update: nothing pending.' 'Green'
    }
    else {
        Write-Log ("Windows Update: {0} update(s) pending:" -f $updates.Count)
        for ($i = 0; $i -lt $updates.Count; $i++) {
            Write-Log ('  - {0}' -f $updates.Item($i).Title)
        }

        if (-not $ReportOnly) {
            $resultWords = @{
                0 = 'NotStarted'; 1 = 'InProgress'; 2 = 'Succeeded'
                3 = 'SucceededWithErrors'; 4 = 'Failed'; 5 = 'Aborted'
            }

            $toDownload = New-Object -ComObject Microsoft.Update.UpdateColl
            $skippedInputCount = 0
            for ($i = 0; $i -lt $updates.Count; $i++) {
                $u = $updates.Item($i)
                $needsUserInput = $false
                try { $needsUserInput = [bool]$u.InstallationBehavior.CanRequestUserInput } catch { $needsUserInput = $false }
                if ($needsUserInput) {
                    $skippedInputCount++
                    Write-Log ("Skipping update that requires user input: {0}. Install it from Windows Settings > Windows Update." -f $u.Title) 'Yellow'
                    continue
                }
                if (-not $u.EulaAccepted) { $u.AcceptEula() }
                [void]$toDownload.Add($u)
            }

            if ($skippedInputCount -gt 0) {
                $failCount++
            }

            if ($toDownload.Count -gt 0) {
                $downloader = $wuSession.CreateUpdateDownloader()
                $downloader.Updates = $toDownload
                Write-Log 'Downloading...'
                $dlResult = $null
                try {
                    $dlResult = Invoke-WuDownload -Downloader $downloader
                }
                catch {
                    Write-Log ("Windows Update download failed: {0}" -f $_.Exception.Message) 'Red'
                    $failCount++
                }

                $toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
                $downloadFailCount = 0
                for ($i = 0; $i -lt $toDownload.Count; $i++) {
                    $u = $toDownload.Item($i)
                    if ($u.IsDownloaded) {
                        [void]$toInstall.Add($u)
                    }
                    else {
                        $downloadFailCount++
                        $dlWord = 'Unknown'
                        if ($dlResult) {
                            try {
                                $dlCode = [int]$dlResult.GetUpdateResult($i).ResultCode
                                if ($resultWords[$dlCode]) { $dlWord = $resultWords[$dlCode] }
                            }
                            catch { }
                        }
                        Write-Log ("Update failed to download (result: {0}): {1}" -f $dlWord, $u.Title) 'Red'
                    }
                }

                if ($downloadFailCount -gt 0) {
                    Write-Log ("{0} update(s) failed to download." -f $downloadFailCount) 'Red'
                    if ($dlResult) { $failCount++ }
                }

                if ($toInstall.Count -gt 0) {
                    Write-Log ("Installing {0} update(s)..." -f $toInstall.Count)
                    # One update at a time, with a line before and after each,
                    # and per-update error isolation so one bad update never
                    # prevents the rest from installing.
                    $overallCode = 2
                    for ($i = 0; $i -lt $toInstall.Count; $i++) {
                        $u = $toInstall.Item($i)
                        $num = $i + 1
                        Write-Log ("Installing update {0} of {1}: {2}..." -f $num, $toInstall.Count, $u.Title)
                        try {
                            $single = New-Object -ComObject Microsoft.Update.UpdateColl
                            [void]$single.Add($u)
                            $installer = $wuSession.CreateUpdateInstaller()
                            $installer.Updates = $single
                            $oneResult = Install-OneWuUpdate -Installer $installer -Number $num -Total $toInstall.Count
                            $code = [int]$oneResult.ResultCode
                            $word = $resultWords[$code]
                            if (-not $word) { $word = 'Unknown' }
                            Write-Log ("Installed update {0} of {1} (result: {2})." -f $num, $toInstall.Count, $word)
                            if ($code -ne 2 -and $code -ne 3) { $overallCode = 4 }
                            elseif ($code -eq 3 -and $overallCode -eq 2) { $overallCode = 3 }
                            if ($oneResult.RebootRequired) { $rebootNeeded = $true }
                        }
                        catch {
                            Write-Log ("Installed update {0} of {1} (result: Failed): {2}" -f $num, $toInstall.Count, $_.Exception.Message) 'Red'
                            $overallCode = 4
                            if ($rebootNeeded) {
                                Write-Log 'An earlier update in this run requested a restart; restart and run again to retry remaining updates.' 'Yellow'
                            }
                        }
                    }
                    Write-Log ("Install result code: {0} (2 = succeeded, 3 = succeeded with errors)" -f $overallCode)
                    if ($overallCode -eq 3) {
                        Write-Log 'Windows Update finished with errors on one or more updates.' 'Yellow'
                    }
                    elseif ($overallCode -ne 2) {
                        $failCount++
                    }
                }
            }
        }
    }
}
catch {
    Write-Log ("Windows Update step failed: {0}" -f $_.Exception.Message) 'Red'
    $failCount++
}

# ------------------------------------------- step 2: Store apps (winget) --
Write-Section 'Step 2 of 4: Microsoft Store and app updates (winget)'

try {
    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $winget) {
        Write-Log 'winget not found. Install "App Installer" from the Microsoft Store, then re-run.' 'Yellow'
        $failCount++
    }
    elseif ($ReportOnly) {
        Write-Log 'Apps with updates available:'
        # Streamed straight through with stderr merged safely under
        # ErrorActionPreference=Continue so NativeCommandError never aborts the
        # run and stderr lands in the timestamped log file too.
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $winget.Source upgrade --accept-source-agreements --disable-interactivity 2>&1 | ForEach-Object {
                $line = Format-ConsoleLine ([string]$_)
                if ($line.Length -gt 0) { Write-Log $line }
            }
            $wgCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $prevEap
        }
        $wgHex = '0x{0:X8}' -f ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$wgCode), 0))
        if ($wgCode -eq 0) {
            # Clean check.
        }
        elseif ($wgHex -eq '0x8A150014' -or $wgHex -eq '0x8A15002B') {
            Write-Log 'winget: nothing applicable to upgrade.' 'Green'
        }
        else {
            Write-Log ("winget exited with code {0} ({1})." -f $wgCode, $wgHex) 'Yellow'
            $failCount++
        }
    }
    else {
        Write-Log 'Upgrading all apps (this includes the Xbox app, Game Bar and Armoury Crate)...'
        # --include-unknown is omitted on purpose: forcing upgrades on packages
        # whose installed version cannot be read causes false failures and
        # unintended reinstalls.
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            & $winget.Source upgrade --all --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 | ForEach-Object {
                $line = Format-ConsoleLine ([string]$_)
                if ($line.Length -gt 0) { Write-Log $line }
            }
            $wgCode = $LASTEXITCODE
        }
        finally {
            $ErrorActionPreference = $prevEap
        }
        $wgHex = '0x{0:X8}' -f ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$wgCode), 0))
        if ($wgCode -eq 0) {
            Write-Log 'winget upgrade finished.'
        }
        elseif ($wgHex -eq '0x8A150014' -or $wgHex -eq '0x8A15002B') {
            Write-Log 'winget: nothing applicable to upgrade.' 'Green'
            Write-Log 'winget upgrade finished.'
        }
        elseif ($wgHex -eq '0x8A15002C') {
            Write-Log ("winget upgrade finished with errors (some apps could not be upgraded; exit code {0} / {1})." -f $wgCode, $wgHex) 'Red'
            $failCount++
        }
        else {
            Write-Log ("winget upgrade finished with errors (exit code {0} / {1})." -f $wgCode, $wgHex) 'Red'
            $failCount++
        }
    }
}
catch {
    Write-Log ("winget step failed: {0}" -f $_.Exception.Message) 'Red'
    $failCount++
}

# ------------------------------------------- step 3: ASUS BIOS check ------
Write-Section 'Step 3 of 4: ASUS BIOS check (official ASUS support service)'

try {
    $bios = Get-CimInstance Win32_BIOS
    $installedRaw = [string]$bios.SMBIOSBIOSVersion
    Write-Log ("Installed BIOS string: {0} (released {1})" -f $installedRaw, $bios.ReleaseDate)

    # Prefer the model-qualified version (e.g. RC73YA.312), falling back to a
    # trailing dotted numeric version. Never default to 0, because 0 would
    # falsely report every real BIOS as newer.
    $installedMatch = [regex]::Match($installedRaw, ("{0}\.(\d+)" -f [regex]::Escape($ModelTag)), [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $installedMatch.Success) {
        $installedMatch = [regex]::Match($installedRaw, '\.(\d+)\s*$')
    }
    if (-not $installedMatch.Success) {
        Write-Log ("Could not parse the installed BIOS version from '{0}'. Check manually: Armoury Crate SE > Settings > Update Center." -f $installedRaw) 'Yellow'
        $failCount++
    }
    else {
        $installedVer = [int]$installedMatch.Groups[1].Value

        Write-Log 'Asking the ASUS support service for the latest BIOS...'
        Write-Log "Support page for this model: $AsusBiosUrl"

        # The support page is a script-driven app: its BIOS list is not in the
        # page HTML any more, the page loads it from ASUS's support API. Ask
        # the same API and pick the newest "BIOS Update for Windows" package
        # from the reply (the list also holds EZ Flash zips and other firmware,
        # which are not this).
        $apiReply = Invoke-RestMethod -Uri $AsusBiosApiUrl -TimeoutSec 60 -UserAgent 'Mozilla/5.0 (Windows NT 10.0; Win64; x64)'
        $biosFiles = @()
        if ($apiReply -and $apiReply.Result -and $apiReply.Result.Obj) {
            foreach ($group in @($apiReply.Result.Obj)) {
                foreach ($file in @($group.Files)) {
                    if ($file.Title -eq 'BIOS Update for Windows' -and $file.Version -match '^\d+$') {
                        $biosFiles += $file
                    }
                }
            }
        }
        $latestFile = $biosFiles | Sort-Object { [int]$_.Version } -Descending | Select-Object -First 1

        if (-not $latestFile) {
            Write-Log 'Could not read the latest BIOS version from the ASUS support service.' 'Yellow'
            Write-Log 'Check manually: Armoury Crate SE > Settings > Update Center.' 'Yellow'
            $failCount++
        }
        else {
            $latestVer = [int]$latestFile.Version
            Write-Log ("Latest BIOS on ASUS site: {0}" -f $latestVer)

            if ($installedVer -ge $latestVer) {
                Write-Log 'BIOS is up to date.' 'Green'
            }
            else {
                Write-Log ("A newer BIOS is available: installed {0}, latest {1}." -f $installedVer, $latestVer) 'Yellow'

                $dlUrl = $null
                $dlUri = $null
                $dlRejected = $false
                if ($latestFile.DownloadUrl -and $latestFile.DownloadUrl.Global) {
                    $rawDl = [string]$latestFile.DownloadUrl.Global
                    if ($rawDl -match '^https://') {
                        $dlUrl = $rawDl
                    }
                    elseif ($rawDl.StartsWith('/')) {
                        $dlUrl = "https://$AsusDownloadHost$rawDl"
                    }
                }

                # Strictly validate host, scheme, extension, and model tag so an
                # unexpected API reply cannot download another model's firmware
                # or a non-ASUS file.
                if ($dlUrl) {
                    $parsedUri = $null
                    $uriOk = [uri]::TryCreate($dlUrl, [UriKind]::Absolute, [ref]$parsedUri)
                    if (-not $uriOk -or
                        $parsedUri.Scheme -ne 'https' -or
                        $parsedUri.Host -ne $AsusDownloadHost -or
                        $parsedUri.AbsolutePath -notmatch ("{0}" -f [regex]::Escape($ModelTag)) -or
                        $parsedUri.AbsolutePath -notmatch '\.exe$') {
                        Write-Log ("The download link found ({0}) does not match {1} on {2} as an .exe, so it will not be downloaded automatically." -f $dlUrl, $ModelTag, $AsusDownloadHost) 'Yellow'
                        $dlUrl = $null
                        $dlRejected = $true
                        $failCount++
                    }
                    else {
                        $dlUri = $parsedUri
                    }
                }

                if (-not $ReportOnly -and $dlUrl -and $dlUri) {
                    $fileName = [IO.Path]::GetFileName($dlUri.AbsolutePath)
                    if (-not $fileName) {
                        throw "Could not determine a filename from BIOS download URL: $dlUrl"
                    }
                    $exePath = Join-Path $WorkFolder $fileName
                    Write-Log ("Downloading official package: {0}" -f $dlUrl)
                    Invoke-WebRequest -Uri $dlUrl -OutFile $exePath -UseBasicParsing -TimeoutSec 600

                    # Fail-closed verification: ASUS must supply a valid SHA-256
                    # and the downloaded .exe must match it AND carry a valid
                    # ASUSTeK Authenticode signature before it can be run.
                    $expectedHash = [string]$latestFile.sha256
                    $verifyOk = $true
                    if ($expectedHash -notmatch '^[0-9a-fA-F]{64}$') {
                        Write-Log 'The ASUS API reply did not include a valid SHA-256 for this BIOS package. It will not be run.' 'Red'
                        $verifyOk = $false
                        $failCount++
                    }
                    else {
                        $actualHash = (Get-FileHash -Path $exePath -Algorithm SHA256).Hash
                        if ($actualHash -ne $expectedHash) {
                            Write-Log ("The downloaded BIOS package failed its SHA-256 check (expected {0}, got {1}). It will not be run." -f $expectedHash, $actualHash) 'Red'
                            $verifyOk = $false
                            $failCount++
                        }
                    }

                    if ($verifyOk) {
                        $sig = Get-AuthenticodeSignature -FilePath $exePath
                        $subject = if ($sig.SignerCertificate) { [string]$sig.SignerCertificate.Subject } else { '' }
                        if ($sig.Status -ne 'Valid' -or $subject -notmatch 'ASUSTeK') {
                            Write-Log ("The downloaded BIOS package failed its Authenticode signature check (status: {0}). It will not be run." -f $sig.Status) 'Red'
                            $verifyOk = $false
                            $failCount++
                        }
                    }

                    if (-not $verifyOk) {
                        Remove-Item -Path $exePath -Force -ErrorAction SilentlyContinue
                        Write-Log ("Deleted the unverified package. Download BIOS {0} yourself from the ASUS page above instead." -f $latestVer) 'Yellow'
                    }
                    else {
                        $exe = Get-Item $exePath
                        # Safety gate: firmware only on AC power.
                        # BatteryStatus 2 is only one AC state (3 = fully charged,
                        # 6-9 = charging variants), so ask Windows directly.
                        Add-Type -AssemblyName System.Windows.Forms
                        $powerStatus = [System.Windows.Forms.SystemInformation]::PowerStatus
                        $onAc = $powerStatus.PowerLineStatus -eq 'Online'
                        $battPct = [int][math]::Round($powerStatus.BatteryLifePercent * 100)
                        if ($battPct -ge 0 -and $battPct -le 100) {
                            Write-Log ("Power status: AC online={0}, battery={1}%." -f $onAc, $battPct)
                        }
                        if (-not $onAc) {
                            Write-Log 'NOT running the BIOS update: the Ally is not plugged into AC power.' 'Red'
                            Write-Log ("Plug in, then run the installer yourself: {0}" -f $exe.FullName) 'Yellow'
                        }
                        else {
                            $go = $false
                            if ($AutoFirmware -and $NonInteractive) {
                                # -AutoFirmware must never combine with a hidden
                                # window: that would be a silent firmware run.
                                Write-Log 'Not running the BIOS installer: -AutoFirmware is refused when running non-interactively.' 'Yellow'
                                Write-Log ("Run it yourself when ready (plugged in): {0}" -f $exe.FullName) 'Yellow'
                            }
                            elseif ($AutoFirmware) {
                                $go = $true
                            }
                            elseif ($NonInteractive) {
                                Write-Log 'Not running the BIOS installer from the GUI: firmware needs a deliberate yes.' 'Yellow'
                                Write-Log ("Run it yourself when ready (plugged in): {0}" -f $exe.FullName) 'Yellow'
                            }
                            else {
                                $answer = Read-Host "Run the BIOS installer now ($($exe.Name))? Type Y to continue"
                                $go = ($answer -eq 'Y' -or $answer -eq 'y')
                            }
                            if ($go) {
                                Write-Log ("Running BIOS installer: {0}" -f $exe.FullName)
                                $biosProc = Start-Process -FilePath $exe.FullName -Wait -PassThru
                                $biosExit = $biosProc.ExitCode
                                if ($biosExit -eq 0 -or $biosExit -eq 3010) {
                                    $rebootNeeded = $true
                                    Write-Log 'BIOS installer finished.'
                                }
                                else {
                                    Write-Log ("BIOS installer exited without completing (exit code {0})." -f $biosExit) 'Yellow'
                                }
                            }
                            elseif (-not $NonInteractive) {
                                Write-Log ("Skipped. You can run it later from: {0}" -f $exe.FullName) 'Yellow'
                            }
                        }
                    }
                }
                elseif (-not $ReportOnly -and -not $dlUrl -and -not $dlRejected) {
                    Write-Log 'Could not find a valid direct download link in the ASUS data. Get it from Armoury Crate SE > Settings > Update Center, or the ASUS page above.' 'Yellow'
                }
            }
        }
    }
}
catch {
    Write-Log ("ASUS BIOS check failed: {0}" -f $_.Exception.Message) 'Red'
    $failCount++
}

# ------------------------------------------- step 4: Armoury Crate --------
Write-Section 'Step 4 of 4: Armoury Crate SE (the last place to check)'

try {
    $acApp = Get-StartApps | Where-Object { $_.Name -match 'Armoury Crate' } | Select-Object -First 1
    if ($ReportOnly) {
        Write-Log 'Report only: not opening Armoury Crate. Check Settings > Update Center there for anything left (for example MCU firmware).'
    }
    elseif ($acApp) {
        Write-Log 'Opening Armoury Crate SE. Check Settings > Update Center for anything left (for example MCU firmware), and turn on "Automatic Essential Update" while you are there so this step mostly does itself in future.'
        Start-Process "shell:AppsFolder\$($acApp.AppID)"
    }
    else {
        Write-Log 'Armoury Crate SE was not found in the Start apps list. Open it from the Command Center button instead.' 'Yellow'
        $failCount++
    }
}
catch {
    Write-Log ("Could not open Armoury Crate SE: {0}" -f $_.Exception.Message) 'Yellow'
    $failCount++
}

# ------------------------------------------------------------- summary ------
Write-Section 'Summary'
Write-Log "Done. Log saved to $LogFile"
if (($ReportOnly -or $ForceFull) -and $wuSearchOk -and -not (Test-Path $firstRunMarker)) {
    New-Item -ItemType File -Force -Path $firstRunMarker | Out-Null
    if ($forcedReport) {
        Write-Log 'First run complete. The next run will do the full update.' 'Green'
    }
}
if ($rebootNeeded) {
    Write-Log 'A restart is needed to finish installing updates.' 'Yellow'
    if (-not $ReportOnly -and $NonInteractive) {
        Write-Log 'Restart when you are ready to finish the updates.' 'Yellow'
    }
    elseif (-not $ReportOnly) {
        $answer = Read-Host 'Restart now? Type Y to restart'
        if ($answer -eq 'Y' -or $answer -eq 'y') {
            Restart-Computer
        }
    }
}
elseif ($rebootPreExisting) {
    Write-Log 'A restart was already pending before this run. Restart the Ally when you are ready to clear it.' 'Yellow'
}
else {
    Write-Log 'No restart is pending.' 'Green'
}
if ($failCount -gt 0) {
    Write-Log ("{0} step(s) reported problems. See the log above for details." -f $failCount) 'Red'
    exit 1
}
