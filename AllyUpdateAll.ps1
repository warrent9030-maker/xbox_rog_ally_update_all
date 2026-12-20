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
         into AC power.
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
    AC power is still required. Not recommended.

.PARAMETER NonInteractive
    Never ask a typed question. Used by the GUI, which runs this script in a
    hidden window: a Read-Host prompt there would hang forever, unseen.
    Anything that would have prompted is logged and skipped instead.

.NOTES
    Author: Warren Taylor with Muse
    Model : ROG Xbox Ally (2025) RC73YA. The ASUS URLs below are for this model;
            change them if you adapt this for another Ally.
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
$ScriptVersion = '1.3.2'
$UpdateBaseUrl = 'https://raw.githubusercontent.com/warrent9030-maker/xbox_rog_ally_update_all/main'
$UpdateFiles   = @('AllyUpdateAll.ps1', 'AllyUpdateAll-Gui.ps1', 'Install-AllyUpdateAll.ps1')

# ---------------------------------------------------------------- config ----
$ModelName   = 'ROG Xbox Ally (RC73YA)'
$AsusBiosUrl = 'https://rog.asus.com/gaming-handhelds/rog-ally/rog-xbox-ally-2025/helpdesk_bios/'
# The support page is a script-driven app: its BIOS list is not in the page
# HTML, it is loaded from ASUS's support API below (the same call the page
# itself makes). The numbers in the API address are this model's entries in
# that API, read from the support page's own data; if you adapt this script
# for another Ally, change them together with the two lines above.
$AsusBiosApiUrl   = 'https://rog.asus.com/support/webapi/ProductV2/GetPDBIOS?website=global&model=ROG-XBOX-Ally-2025&pdid=34099&m1id=32331&cpu=&LevelTagId=239545'
$AsusDownloadHost = 'https://dlcdnets.asus.com'
$WorkFolder  = Join-Path $env:USERPROFILE 'Downloads\AllyUpdateAll'
$LogFile     = Join-Path $WorkFolder ("AllyUpdateAll-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

# ------------------------------------------------------------ elevation -----
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Re-launching as administrator...'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($ReportOnly)   { $argList += '-ReportOnly' }
    if ($AutoFirmware) { $argList += '-AutoFirmware' }
    if ($ForceFull)    { $argList += '-ForceFull' }
    if ($NonInteractive) { $argList += '-NonInteractive' }
    if ($SkipSelfUpdate) { $argList += '-SkipSelfUpdate' }
    if ($Relaunched)     { $argList += '-Relaunched' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
    exit
}

New-Item -ItemType Directory -Force -Path $WorkFolder | Out-Null

function Write-Log {
    param([string]$Message, [string]$Colour = 'Gray')
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message
    Write-Host $line -ForegroundColor $Colour
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
}

function Write-Section {
    param([string]$Title)
    Write-Log ''
    Write-Log ('=' * 70) 'Cyan'
    Write-Log $Title 'Cyan'
    Write-Log ('=' * 70) 'Cyan'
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

function Invoke-WuDownload {
    # Downloads whatever is in the downloader's Updates collection.
    param($Downloader)

    $job = $null
    try { $job = $Downloader.BeginDownload($null, $null, $null) } catch { $job = $null }
    if (-not $job) {
        try { $job = $Downloader.BeginDownload($null, $null) } catch { $job = $null }
    }
    if (-not $job) {
        [void]$Downloader.Download()
        return
    }
    try {
        $started = Get-Date
        $lastBeat = Get-Date
        while (-not $job.IsCompleted) {
            Start-Sleep -Seconds 10
            if (((Get-Date) - $lastBeat).TotalSeconds -ge 120) {
                $mins = [int]((Get-Date) - $started).TotalMinutes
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
        # Finalise the job. Whether each update actually landed is checked
        # by the caller through IsDownloaded, exactly as before, so a
        # finalise hiccup here must not fail the step on its own.
        try { [void]$job.GetResult() } catch { }
    }
    finally {
        try { $job.CleanUp() } catch { }
    }
}

function Install-OneWuUpdate {
    # Installs whatever is in the installer's Updates collection (the
    # caller puts exactly one update in it) and returns the result object,
    # the same IInstallationResult the synchronous Install() returns.
    param($Installer, [int]$Number, [int]$Total)

    $job = $null
    try { $job = $Installer.BeginInstall($null, $null, $null) } catch { $job = $null }
    if (-not $job) {
        try { $job = $Installer.BeginInstall($null, $null) } catch { $job = $null }
    }
    if (-not $job) {
        return $Installer.Install()
    }
    try {
        $started = Get-Date
        $lastBeat = Get-Date
        while (-not $job.IsCompleted) {
            Start-Sleep -Seconds 10
            if (((Get-Date) - $lastBeat).TotalSeconds -ge 120) {
                $mins = [int]((Get-Date) - $started).TotalMinutes
                Write-Log ("Still installing update {0} of {1}... ({2} min elapsed)" -f $Number, $Total, $mins)
                $lastBeat = Get-Date
            }
        }
        return $job.GetResult()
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

Write-Section "AllyUpdateAll - $ModelName"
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
if ($ReportOnly) {
    Write-Log 'Report only: skipping the self-update check.'
}
elseif (-not $SkipSelfUpdate -and -not $Relaunched) {
    $stageDir = Join-Path $WorkFolder 'self-update'
    $remoteVersionText = $null
    try {
        Write-Log "Checking GitHub for a newer AllyUpdateAll (this version: $ScriptVersion)..."
        $remoteVersionText = (Invoke-WebRequest -Uri "$UpdateBaseUrl/version.txt" -UseBasicParsing -TimeoutSec 15).Content.Trim()
        if ([version]$remoteVersionText -gt [version]$ScriptVersion) {
            Write-Log ("AllyUpdateAll {0} is available. Downloading it..." -f $remoteVersionText) 'Yellow'
            New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
            foreach ($fileName in $UpdateFiles) {
                Invoke-WebRequest -Uri "$UpdateBaseUrl/$fileName" -OutFile (Join-Path $stageDir $fileName) -TimeoutSec 60
                $stagedFile = Join-Path $stageDir $fileName
                if (-not (Test-Path $stagedFile) -or (Get-Item $stagedFile).Length -eq 0) {
                    throw "Downloaded $fileName is missing or empty."
                }
            }
        }
        else {
            Write-Log 'AllyUpdateAll is up to date.' 'Green'
            $remoteVersionText = $null
        }
    }
    catch {
        Write-Log ("Self-update check or download failed ({0}). Carrying on with version {1}." -f $_.Exception.Message, $ScriptVersion) 'Yellow'
        $remoteVersionText = $null
    }

    if ($remoteVersionText) {
        # Replace all three scripts as a set, verifying each copy landed.
        # If anything fails partway, roll every file back from its .bak so
        # the installed set is never a mix of old and new versions.
        try {
            foreach ($fileName in $UpdateFiles) {
                $staged = Join-Path $stageDir $fileName
                $dest = Join-Path $PSScriptRoot $fileName
                if (Test-Path $dest) { Copy-Item $dest "$dest.bak" -Force }
                Copy-Item $staged $dest -Force
                if ((Get-Item $dest).Length -ne (Get-Item $staged).Length) {
                    throw "Copy of $fileName did not verify."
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
                Start-Process powershell.exe -ArgumentList $relaunchArgs
                exit
            }
        }
        catch {
            Write-Log ("Self-update failed partway ({0}). Rolling back to version {1}." -f $_.Exception.Message, $ScriptVersion) 'Red'
            foreach ($fileName in $UpdateFiles) {
                $dest = Join-Path $PSScriptRoot $fileName
                if (Test-Path "$dest.bak") { Copy-Item "$dest.bak" $dest -Force }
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
            $toDownload = New-Object -ComObject Microsoft.Update.UpdateColl
            for ($i = 0; $i -lt $updates.Count; $i++) {
                $u = $updates.Item($i)
                if (-not $u.EulaAccepted) { $u.AcceptEula() }
                [void]$toDownload.Add($u)
            }

            $downloader = $wuSession.CreateUpdateDownloader()
            $downloader.Updates = $toDownload
            Write-Log 'Downloading...'
            Invoke-WuDownload -Downloader $downloader

            $toInstall = New-Object -ComObject Microsoft.Update.UpdateColl
            for ($i = 0; $i -lt $toDownload.Count; $i++) {
                if ($toDownload.Item($i).IsDownloaded) { [void]$toInstall.Add($toDownload.Item($i)) }
            }

            if ($toInstall.Count -gt 0) {
                Write-Log ("Installing {0} update(s)..." -f $toInstall.Count)
                # One update at a time, with a line before and after each,
                # so a long batch reports as it goes instead of going
                # silent until the whole lot returns. The per-update
                # results are combined into one overall result code at
                # the end, which feeds the failure count exactly as the
                # single batch result used to.
                $resultWords = @{
                    0 = 'NotStarted'; 1 = 'InProgress'; 2 = 'Succeeded'
                    3 = 'SucceededWithErrors'; 4 = 'Failed'; 5 = 'Aborted'
                }
                $overallCode = 2
                for ($i = 0; $i -lt $toInstall.Count; $i++) {
                    $u = $toInstall.Item($i)
                    $num = $i + 1
                    Write-Log ("Installing update {0} of {1}: {2}..." -f $num, $toInstall.Count, $u.Title)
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
                Write-Log ("Install result code: {0} (2 = succeeded, 3 = succeeded with errors)" -f $overallCode)
                if ($overallCode -ne 2 -and $overallCode -ne 3) { $failCount++ }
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
    }
    elseif ($ReportOnly) {
        Write-Log 'Apps with updates available:'
        # Streamed straight through the pipe (not captured into a variable
        # first) so each line is logged as winget produces it, instead of
        # everything arriving in one lump when winget exits.
        winget upgrade --accept-source-agreements --disable-interactivity | ForEach-Object { Write-Log $_ }
        if ($LASTEXITCODE -ne 0) {
            Write-Log ("winget exited with code {0}." -f $LASTEXITCODE) 'Yellow'
            $failCount++
        }
    }
    else {
        Write-Log 'Upgrading all apps (this includes the Xbox app, Game Bar and Armoury Crate)...'
        # Streamed line by line as above, so a long app update run reports
        # as it goes rather than sitting silent until it finishes.
        winget upgrade --all --include-unknown --accept-package-agreements --accept-source-agreements --disable-interactivity | ForEach-Object { Write-Log $_ }
        if ($LASTEXITCODE -ne 0) {
            Write-Log ("winget upgrade finished with errors (exit code {0})." -f $LASTEXITCODE) 'Red'
            $failCount++
        }
        else {
            Write-Log 'winget upgrade finished.'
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

    $installedMatch = [regex]::Match($installedRaw, '(\d{3})')
    $installedVer = if ($installedMatch.Success) { [int]$installedMatch.Groups[1].Value } else { 0 }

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
            if ($latestFile.DownloadUrl -and $latestFile.DownloadUrl.Global) {
                $dlUrl = $AsusDownloadHost + $latestFile.DownloadUrl.Global
            }
            # The download has to be for this model and, ideally, this
            # version. An unexpected API reply must not pair the announced
            # version with some other model's package.
            if ($dlUrl -and $dlUrl -notmatch 'RC73YA' -and $dlUrl -notmatch [string]$latestVer) {
                Write-Log ("The download link found ({0}) does not mention this model or BIOS {1}, so it will not be downloaded automatically." -f $dlUrl, $latestVer) 'Yellow'
                $dlUrl = $null
            }
            if (-not $ReportOnly -and $dlUrl) {
                # The Windows package is a single self-contained installer
                # .exe now, not a zip that needs extracting.
                $exePath = Join-Path $WorkFolder ([IO.Path]::GetFileName($dlUrl))
                Write-Log ("Downloading official package: {0}" -f $dlUrl)
                Invoke-WebRequest -Uri $dlUrl -OutFile $exePath -TimeoutSec 600

                # ASUS publishes a SHA-256 for the package in the same API
                # reply. If the download does not match it, do not run it.
                $hashOk = $true
                if ($latestFile.sha256) {
                    $actualHash = (Get-FileHash -Path $exePath -Algorithm SHA256).Hash
                    if ($actualHash -ne $latestFile.sha256) {
                        Write-Log ("The downloaded BIOS package failed its SHA-256 check (expected {0}, got {1}). It will not be run." -f $latestFile.sha256, $actualHash) 'Red'
                        $hashOk = $false
                        $failCount++
                    }
                }

                if (-not $hashOk) {
                    Write-Log ("The unverified package is at {0}. Download BIOS {1} yourself from the ASUS page above instead." -f $exePath, $latestVer) 'Yellow'
                }
                else {
                    $exe = Get-Item $exePath
                    # Safety gate: firmware only on AC power.
                    # BatteryStatus 2 is only one AC state (3 = fully charged,
                    # 6-9 = charging variants), so ask Windows directly.
                    Add-Type -AssemblyName System.Windows.Forms
                    $onAc = [System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Online'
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
                            Start-Process -FilePath $exe.FullName -Wait
                            $rebootNeeded = $true
                            Write-Log 'BIOS installer finished.'
                        }
                        elseif (-not $NonInteractive) {
                            Write-Log ("Skipped. You can run it later from: {0}" -f $exe.FullName) 'Yellow'
                        }
                    }
                }
            }
            elseif (-not $ReportOnly) {
                Write-Log 'Could not find a direct download link in the ASUS data. Get it from Armoury Crate SE > Settings > Update Center, or the ASUS page above.' 'Yellow'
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
    }
}
catch {
    Write-Log ("Could not open Armoury Crate SE: {0}" -f $_.Exception.Message) 'Yellow'
}

# ------------------------------------------------------------- summary ------
Write-Section 'Summary'
Write-Log "Done. Log saved to $LogFile"
if ($ReportOnly -and $wuSearchOk) {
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
