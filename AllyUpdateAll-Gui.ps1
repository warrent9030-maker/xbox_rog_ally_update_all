<#
.SYNOPSIS
    AllyUpdateAll GUI - a simple window for AllyUpdateAll.ps1.

.DESCRIPTION
    Big buttons, made for a handheld screen and a controller-driven desktop:
      - "Check only" runs AllyUpdateAll.ps1 -ReportOnly and shows what is pending.
      - "Update everything" runs the full update (the first ever run is still
        report only, that safety behaviour lives in AllyUpdateAll.ps1 itself).

    While a run goes, the window shows a step list (self-update check,
    Windows Update, Microsoft Store apps, ASUS BIOS check, Armoury Crate)
    with a plain state per step, a progress bar and a plain-English status
    line. The updater's raw output still streams into a log pane, hidden
    behind a "Show details" button, for when the details matter.

    When a finished run leaves a restart owed - because its own updates
    need one, or because one was already pending before the run started -
    the end screen offers a "Restart now" button: one confirmation, then
    a 30-second countdown with an on-screen "Cancel restart" button. A
    check-only run only ever offers it for a restart that was already
    pending; it installed nothing, so it never asks to restart for its own
    work.

    The step states come from reading the updater's own log lines as they
    stream in; the mapping lives in Get-LogLineInfo below and changes
    nothing about how the updater itself runs.

    AllyUpdateAll.ps1 must sit in the same folder as this file.
    The window re-launches itself as administrator if needed.

.PARAMETER FunctionsOnly
    Load only the pure log-parsing helper functions (used by automated tests)
    without elevating or opening the window.
#>

[CmdletBinding()]
param(
    [switch]$FunctionsOnly
)

$ErrorActionPreference = 'Stop'

$AppVersion = '1.3.3'

# ------------------------------------------- log parsing (pure functions) -
# These three functions turn the updater's streamed output into step states
# and plain-English summaries. They touch no controls, so they can be
# exercised on their own with sample log lines (e.g. via -FunctionsOnly).

function Get-CompleteLines {
    # Splits streamed text into whole lines. Streamed chunks can end
    # mid-line or mid-CRLF, so whatever is left over comes back in Buffer
    # and the caller feeds it in again with the next chunk. ANSI escape
    # sequences are stripped and carriage-return progress updates within a
    # line collapse to the final non-blank frame.
    param([string]$Buffer, [string]$NewText)

    $text = $Buffer + $NewText
    $lines = New-Object System.Collections.ArrayList
    $start = 0
    while ($true) {
        $nl = $text.IndexOf("`n", $start)
        if ($nl -lt 0) { break }
        $rawLine = $text.Substring($start, $nl - $start)
        $start = $nl + 1
        $rawLine = [regex]::Replace($rawLine, '\x1B\[[0-?]*[ -/]*[@-~]', '')
        $rawLine = $rawLine.TrimEnd("`r")
        if ($rawLine.Contains("`r")) {
            $segments = $rawLine.Split("`r")
            $picked = ''
            for ($i = $segments.Count - 1; $i -ge 0; $i--) {
                if ($segments[$i].Trim().Length -gt 0) {
                    $picked = $segments[$i]
                    break
                }
            }
            $rawLine = $picked
        }
        [void]$lines.Add($rawLine)
    }
    return [pscustomobject]@{ Lines = @($lines.ToArray()); Buffer = $text.Substring($start) }
}

function Get-LogLineInfo {
    # Reads one updater log line and says what it means for the step list.
    # Returns $null for lines that change nothing, otherwise an object:
    #   Step      - 0 self-update, 1 Windows Update, 2 Store apps,
    #               3 BIOS check, 4 Armoury Crate; -1 when not step-bound
    #   Kind      - Start, Activity, Done, Note, Problem or Flag
    #   Detail    - short text for the step's row (Done, Note, Problem)
    #   Activity  - plain-English "what is happening now" (Start, Activity)
    #   Attention - plain-English problem for the end-of-run summary
    #   Flag      - run-wide flag name (Kind Flag): ReportOnly, FirstRun,
    #               Reboot, RebootPreExisting, Summary, Problems
    #   SetFlag   - side flag any kind can carry: BiosNewer (FlagText is
    #               the version), BiosSkippedGui, BiosNoAc, BiosRan,
    #               BiosCancelled
    param([string]$Line)

    if (-not $Line) { return $null }
    $s = $Line -replace '^\[\d{2}:\d{2}:\d{2}\]\s*', ''
    $s = $s.Trim()
    if (-not $s) { return $null }
    if ($s -match '^=+$') { return $null }

    $info = [pscustomobject]@{
        Step = -1; Kind = ''; Detail = ''; Activity = ''
        Attention = ''; Flag = ''; FlagText = ''; SetFlag = ''
    }

    # Section headers: a new step finishes whichever step was running.
    if ($s -match '^Step (\d) of 4:') {
        $info.Step = [int]$Matches[1]; $info.Kind = 'Start'; return $info
    }
    if ($s -eq 'Summary') {
        $info.Kind = 'Flag'; $info.Flag = 'Summary'; return $info
    }

    # ---- self-update (step 0) ----
    if ($s -match '^Checking GitHub for a newer AllyUpdateAll') {
        $info.Step = 0; $info.Kind = 'Start'
        $info.Activity = 'Checking GitHub for a newer AllyUpdateAll...'
        return $info
    }
    if ($s -match '^Report only: skipping the self-update check') {
        $info.Step = 0; $info.Kind = 'Done'; $info.Detail = 'Skipped on check-only runs'
        return $info
    }
    if ($s -match '^AllyUpdateAll is up to date') {
        $info.Step = 0; $info.Kind = 'Done'; $info.Detail = 'Up to date'
        return $info
    }
    if ($s -match '^AllyUpdateAll (\S+) is available\. Downloading it') {
        $info.Step = 0; $info.Kind = 'Activity'
        $info.Activity = "Downloading AllyUpdateAll $($Matches[1])..."
        return $info
    }
    if ($s -match '^Updated to (\S+)\.') {
        $info.Step = 0; $info.Kind = 'Done'; $info.Detail = "Updated to $($Matches[1])"
        return $info
    }
    if ($s -match '^The new version takes effect from the next run') {
        $info.Step = 0; $info.Kind = 'Note'; $info.Detail = 'Updated - applies next run'
        return $info
    }
    if ($s -match '^Self-update check or download failed') {
        $info.Step = 0; $info.Kind = 'Done'; $info.Detail = 'Could not check - carried on'
        return $info
    }
    if ($s -match '^Self-update failed partway') {
        $info.Step = 0; $info.Kind = 'Problem'; $info.Detail = 'Update failed - rolled back'
        $info.Attention = 'A self-update went wrong partway and was rolled back, so the previous version carried on.'
        return $info
    }

    # ---- run-wide lines ----
    if ($s -match '^This is the first run, so it is REPORT ONLY') {
        $info.Kind = 'Flag'; $info.Flag = 'FirstRun'; return $info
    }
    if ($s -match '^REPORT ONLY mode') {
        $info.Kind = 'Flag'; $info.Flag = 'ReportOnly'; return $info
    }
    if ($s -match '^A restart is needed to finish installing updates') {
        $info.Kind = 'Flag'; $info.Flag = 'Reboot'; return $info
    }
    if ($s -match '^A restart was already pending before this run') {
        $info.Kind = 'Flag'; $info.Flag = 'RebootPreExisting'; return $info
    }
    if ($s -match '^(\d+) step\(s\) reported problems') {
        $info.Kind = 'Flag'; $info.Flag = 'Problems'; $info.FlagText = $Matches[1]
        return $info
    }

    # ---- step 1: Windows Update ----
    if ($s -match '^Searching Windows Update') {
        $info.Step = 1; $info.Kind = 'Activity'; $info.Activity = 'Searching for Windows updates...'
        return $info
    }
    if ($s -match '^Windows Update: nothing pending') {
        $info.Step = 1; $info.Kind = 'Note'; $info.Detail = 'Up to date'
        return $info
    }
    if ($s -match '^Windows Update: (\d+) update\(s\) pending') {
        $info.Step = 1; $info.Kind = 'Note'; $info.Detail = "$($Matches[1]) waiting"
        $info.Activity = "$($Matches[1]) Windows updates found..."
        return $info
    }
    if ($s -match '^Skipping update that requires user input:') {
        $info.Step = 1; $info.Kind = 'Problem'; $info.Detail = 'Needs manual install'
        $info.Attention = 'At least one Windows update needs user input and was skipped. Install it in Windows Settings > Windows Update.'
        return $info
    }
    if ($s -match '^Downloading\.\.\.$') {
        $info.Step = 1; $info.Kind = 'Activity'; $info.Activity = 'Downloading Windows updates...'
        return $info
    }
    if ($s -match '^Windows Update download failed:') {
        $info.Step = 1; $info.Kind = 'Problem'; $info.Detail = 'Download failed'
        $info.Attention = 'Windows Update failed while downloading updates. Show details to see the log.'
        return $info
    }
    if ($s -match '^(\d+) update\(s\) failed to download\.') {
        $info.Step = 1; $info.Kind = 'Problem'; $info.Detail = "$($Matches[1]) failed to download"
        $info.Attention = "$($Matches[1]) Windows update(s) failed to download. Show details to see the log."
        return $info
    }
    if ($s -match '^Installing (\d+) update\(s\)') {
        $info.Step = 1; $info.Kind = 'Activity'
        $info.Activity = "Installing $($Matches[1]) Windows updates..."
        return $info
    }
    if ($s -match '^Still downloading\.\.\. \(\d+ min elapsed, (\d+)% complete\)') {
        $info.Step = 1; $info.Kind = 'Activity'
        $info.Activity = "Downloading Windows updates... $($Matches[1])%"
        return $info
    }
    if ($s -match '^Still downloading') {
        $info.Step = 1; $info.Kind = 'Activity'
        $info.Activity = 'Downloading Windows updates...'
        return $info
    }
    if ($s -match '^Installing update (\d+) of (\d+): (.+)\.\.\.$') {
        $num = $Matches[1]; $total = $Matches[2]; $short = $Matches[3]
        if ($short.Length -gt 44) { $short = $short.Substring(0, 44).TrimEnd() + '...' }
        $info.Step = 1; $info.Kind = 'Activity'
        $info.Detail = "Installing $num of $($total): $short"
        $info.Activity = "Installing Windows update $num of $total..."
        return $info
    }
    if ($s -match '^Still installing update (\d+) of (\d+)') {
        $info.Step = 1; $info.Kind = 'Activity'
        $info.Activity = "Still installing Windows update $($Matches[1]) of $($Matches[2])..."
        return $info
    }
    if ($s -match '^Installed update (\d+) of (\d+) \(result: (\w+)\)') {
        $info.Step = 1; $info.Kind = 'Note'
        if ($Matches[3] -eq 'Failed' -or $Matches[3] -eq 'Aborted') {
            $info.Detail = "Update $($Matches[1]) of $($Matches[2]) did not install"
        }
        elseif ($Matches[3] -eq 'SucceededWithErrors') {
            $info.Detail = "Update $($Matches[1]) of $($Matches[2]) had warnings"
        }
        else {
            $info.Detail = "Installed $($Matches[1]) of $($Matches[2])"
        }
        return $info
    }
    if ($s -match '^Install result code: (\d+)') {
        $code = [int]$Matches[1]
        $info.Step = 1
        if ($code -eq 2) {
            $info.Kind = 'Note'; $info.Detail = 'Installed'
        }
        elseif ($code -eq 3) {
            $info.Kind = 'Problem'; $info.Detail = 'Finished with warnings'
            $info.Attention = 'Windows Update finished, but reported errors on one or more updates (result code 3). Tap Show details to see the log.'
        }
        else {
            $info.Kind = 'Problem'; $info.Detail = 'Problem installing'
            $info.Attention = "Windows Update reported a problem while installing (result code $code)."
        }
        return $info
    }
    if ($s -match '^Windows Update step failed:') {
        $info.Step = 1; $info.Kind = 'Problem'; $info.Detail = 'Failed'
        $info.Attention = 'Windows Update hit a problem and did not finish. Show details to see the log.'
        return $info
    }

    # ---- step 2: Microsoft Store apps (winget) ----
    if ($s -match '^Apps with updates available') {
        $info.Step = 2; $info.Kind = 'Activity'; $info.Activity = 'Checking which apps have updates...'
        return $info
    }
    if ($s -match '^Upgrading all apps') {
        $info.Step = 2; $info.Kind = 'Activity'; $info.Activity = 'Updating apps...'
        return $info
    }
    if ($s -match '^winget not found') {
        $info.Step = 2; $info.Kind = 'Problem'; $info.Detail = 'App Installer missing'
        $info.Attention = 'App updates could not run, because winget (the App Installer) is missing. Install App Installer from the Microsoft Store, then run this again.'
        return $info
    }
    if ($s -match '^(\d+) upgrades? available') {
        $info.Step = 2; $info.Kind = 'Note'; $info.Detail = "$($Matches[1]) waiting"
        return $info
    }
    if ($s -match '^winget: nothing applicable to upgrade\.') {
        $info.Step = 2; $info.Kind = 'Note'; $info.Detail = 'Up to date'
        return $info
    }
    if ($s -match '^winget exited with code') {
        $info.Step = 2; $info.Kind = 'Problem'; $info.Detail = 'Check did not finish'
        $info.Attention = 'The app update check did not finish properly. Show details to see the log.'
        return $info
    }
    if ($s -match '^winget upgrade finished with errors') {
        $info.Step = 2; $info.Kind = 'Problem'; $info.Detail = 'Some apps failed'
        $info.Attention = 'Some app updates did not go through. Show details to see the log.'
        return $info
    }
    if ($s -match '^winget upgrade finished\.') {
        $info.Step = 2; $info.Kind = 'Note'; $info.Detail = 'Apps updated'
        return $info
    }
    if ($s -match '^winget step failed:') {
        $info.Step = 2; $info.Kind = 'Problem'; $info.Detail = 'Failed'
        $info.Attention = 'App updates hit a problem and did not finish. Show details to see the log.'
        return $info
    }

    # ---- step 3: ASUS BIOS check ----
    if ($s -match '^Installed BIOS string:\s+([^\s]+)') {
        $biosToken = $Matches[1]
        if ($biosToken -match '\.(\d+)$') {
            $info.Step = 3; $info.Kind = 'Note'; $info.Detail = "Installed: $($Matches[1])"
            return $info
        }
        return $null
    }
    if ($s -match '^Could not parse the installed BIOS version') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Version unreadable'
        $info.Attention = 'The installed BIOS version could not be read automatically. Check Armoury Crate SE (Settings, then Update Center) for BIOS updates.'
        return $info
    }
    if ($s -match '^Asking the ASUS support service') {
        $info.Step = 3; $info.Kind = 'Activity'; $info.Activity = 'Asking ASUS for the latest BIOS...'
        return $info
    }
    if ($s -match '^Latest BIOS on ASUS site: (\d+)') {
        $info.Step = 3; $info.Kind = 'Note'; $info.Detail = "Latest from ASUS: $($Matches[1])"
        return $info
    }
    if ($s -match '^BIOS is up to date') {
        $info.Step = 3; $info.Kind = 'Note'; $info.Detail = 'Up to date'
        return $info
    }
    if ($s -match '^Could not read the latest BIOS version') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Could not check'
        $info.Attention = 'The BIOS check could not read the ASUS service, so no BIOS comparison was made. Check Armoury Crate SE (Settings, then Update Center) for BIOS updates.'
        return $info
    }
    if ($s -match '^A newer BIOS is available: installed (\d+), latest (\d+)') {
        $info.Step = 3; $info.Kind = 'Note'; $info.Detail = "Newer BIOS $($Matches[2]) available"
        $info.SetFlag = 'BiosNewer'; $info.FlagText = $Matches[2]
        return $info
    }
    if ($s -match '^The download link found .* does not match') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Link failed safety check'
        $info.Attention = 'A newer BIOS was listed, but its download link did not match this model on the official ASUS host, so it was not downloaded. Check Armoury Crate SE (Settings, then Update Center).'
        return $info
    }
    if ($s -match '^Downloading official package:') {
        $info.Step = 3; $info.Kind = 'Activity'; $info.Activity = 'Downloading the BIOS package...'
        return $info
    }
    if ($s -match '^Not running the BIOS installer from the GUI') {
        $info.Step = 3; $info.Kind = 'Note'; $info.SetFlag = 'BiosSkippedGui'
        return $info
    }
    if ($s -match '^NOT running the BIOS update: the Ally is not plugged') {
        $info.Step = 3; $info.Kind = 'Note'; $info.Detail = 'Not run - not plugged in'
        $info.SetFlag = 'BiosNoAc'
        return $info
    }
    if ($s -match '^Running BIOS installer:') {
        $info.Step = 3; $info.Kind = 'Activity'; $info.Activity = 'Running the BIOS installer...'
        $info.SetFlag = 'BiosRan'
        return $info
    }
    if ($s -match '^BIOS installer finished') {
        $info.Step = 3; $info.Kind = 'Note'; $info.Detail = 'BIOS installed'
        return $info
    }
    if ($s -match '^BIOS installer exited without completing') {
        $info.Step = 3; $info.Kind = 'Note'; $info.Detail = 'BIOS not installed'
        $info.SetFlag = 'BiosCancelled'
        return $info
    }
    if ($s -match '^The ASUS API reply did not include a valid SHA-256') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Missing safety checksum'
        $info.Attention = 'ASUS did not supply a valid SHA-256 checksum for the BIOS download, so it was deleted and not run. Nothing was changed.'
        return $info
    }
    if ($s -match '^The downloaded BIOS package failed its SHA-256 check') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Download failed its safety check'
        $info.Attention = 'A BIOS download did not pass its SHA-256 check, so it was deleted and not run. Nothing was changed.'
        return $info
    }
    if ($s -match '^The downloaded BIOS package failed its Authenticode signature check') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Signature check failed'
        $info.Attention = 'A BIOS download did not carry a valid ASUSTeK digital signature, so it was deleted and not run. Nothing was changed.'
        return $info
    }
    if ($s -match '^Could not find a (?:valid )?direct download link') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'No download link'
        $info.Attention = 'A newer BIOS exists, but no direct download was found. Get it from Armoury Crate SE (Settings, then Update Center).'
        return $info
    }
    if ($s -match '^ASUS BIOS check failed:') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Failed'
        $info.Attention = 'The BIOS check hit a problem and did not finish. Show details to see the log.'
        return $info
    }

    # ---- step 4: Armoury Crate ----
    if ($s -match '^Report only: not opening Armoury Crate') {
        $info.Step = 4; $info.Kind = 'Note'; $info.Detail = 'Skipped on check-only runs'
        return $info
    }
    if ($s -match '^Opening Armoury Crate SE') {
        $info.Step = 4; $info.Kind = 'Note'; $info.Detail = 'Opened'
        return $info
    }
    if ($s -match '^Armoury Crate SE was not found') {
        $info.Step = 4; $info.Kind = 'Problem'; $info.Detail = 'Not found'
        $info.Attention = 'Armoury Crate SE was not found. Open it with the Command Center button to check for leftover updates.'
        return $info
    }
    if ($s -match '^Could not open Armoury Crate SE:') {
        $info.Step = 4; $info.Kind = 'Problem'; $info.Detail = 'Could not open'
        $info.Attention = 'Armoury Crate SE could not be opened. Open it with the Command Center button to check for leftover updates.'
        return $info
    }

    return $null
}

function Get-FinalSummary {
    # Builds the end-of-run headline and the plain-English lines under it
    # from everything the run reported, and says whether the end screen
    # should offer the Restart now button (ShowRestart). The button is
    # offered when this run's own updates need a restart (full runs only:
    # a check-only run installed nothing, so it is never offered for
    # that), or when a restart was already pending before the run
    # started, on any kind of run.
    param(
        [object]$ExitCode,
        [string[]]$AttentionItems,
        [int]$ProblemCount,
        [bool]$ReportOnly,
        [bool]$FirstRun,
        [bool]$RebootNeeded,
        [bool]$RebootPreExisting,
        [string]$BiosNewer,
        [string]$BiosOutcome
    )

    $lines = @()
    foreach ($item in $AttentionItems) { $lines += $item }

    if ($BiosNewer) {
        if ($BiosOutcome -eq 'SkippedGui') {
            $lines += "A newer BIOS ($BiosNewer) was downloaded and verified, but not installed: firmware needs a deliberate yes, not a background run. It is saved in Downloads\AllyUpdateAll, ready to run while the Ally is plugged in."
        }
        elseif ($BiosOutcome -eq 'NoAc') {
            $lines += "A newer BIOS ($BiosNewer) was downloaded and verified, but not run, because the Ally was not plugged in. Plug in, then run it from Downloads\AllyUpdateAll."
        }
        elseif ($BiosOutcome -eq 'Cancelled') {
            $lines += "The BIOS installer ($BiosNewer) exited before completing, so no restart was scheduled for it. You can run it again from Downloads\AllyUpdateAll while plugged in."
        }
        elseif ($ReportOnly -and $BiosOutcome -eq 'None') {
            $lines += "A newer BIOS ($BiosNewer) is available. Update everything will download it for you to run while plugged in."
        }
    }
    if ($RebootNeeded -and -not $ReportOnly) {
        $lines += 'Restart the Ally to finish installing the updates.'
    }
    elseif ($RebootPreExisting) {
        $lines += 'A restart was already pending before this run, left over from earlier updates. Restart the Ally to clear it.'
    }
    if ($FirstRun) {
        $lines += 'That was the safety first run, so it only checked. Next time, Update everything will install for real.'
    }

    $hasProblems = ($ProblemCount -gt 0) -or ($null -ne $ExitCode -and $ExitCode -ne 0)
    if ($hasProblems) {
        $headline = 'Finished, but some things need your attention.'
        if ($lines.Count -eq 0) {
            if ($null -ne $ExitCode) {
                $lines += "Something went wrong (exit code $ExitCode). Tap Show details to see the log."
            }
            else {
                $lines += 'Something went wrong. Tap Show details to see the log.'
            }
        }
    }
    elseif ($null -eq $ExitCode) {
        $headline = 'Finished. (The exit code could not be read.)'
    }
    elseif ($ReportOnly) {
        $headline = 'Check complete. Nothing was changed.'
    }
    else {
        $headline = 'All done.'
    }

    $showRestart = ($RebootNeeded -and -not $ReportOnly) -or $RebootPreExisting
    return [pscustomobject]@{ Headline = $headline; Lines = @($lines); ShowRestart = $showRestart }
}

if ($FunctionsOnly) { return }

# ------------------------------------------------------------ elevation -----
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    try {
        Start-Process powershell.exe -Verb RunAs -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`""
        ) | Out-Null
        exit 0
    }
    catch {
        exit 1
    }
}

# Opt into DPI awareness before creating any WinForms window so the UI stays
# sharp on the handheld's 1080p display at 125%-150%+ scaling.
try {
    Add-Type -Namespace 'AllyNative' -Name 'Dpi' -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDpiAwarenessContext(System.IntPtr value);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
'@ -ErrorAction Stop
    try {
        if (-not [AllyNative.Dpi]::SetProcessDpiAwarenessContext([IntPtr](-4))) {
            [void][AllyNative.Dpi]::SetProcessDPIAware()
        }
    }
    catch {
        [void][AllyNative.Dpi]::SetProcessDPIAware()
    }
}
catch { }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$coreScript = Join-Path $PSScriptRoot 'AllyUpdateAll.ps1'
if (-not (Test-Path $coreScript)) {
    [System.Windows.Forms.MessageBox]::Show(
        "AllyUpdateAll.ps1 was not found next to the GUI ($PSScriptRoot). Put both files in the same folder.",
        "Ally Update All v$AppVersion", 'OK', 'Error') | Out-Null
    exit 1
}

# ----------------------------------------------------------- DPI scaling ----
$script:dpiScale = 1.0
try {
    $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
    $script:dpiScale = [math]::Max(1.0, ($g.DpiX / 96.0))
    $g.Dispose()
}
catch { $script:dpiScale = 1.0 }

function Scale-Px {
    param([int]$Px)
    return [int][math]::Round($Px * $script:dpiScale)
}

# ---------------------------------------------------------------- form ------
$script:collapsedHeight = Scale-Px 560
$script:expandedHeight  = Scale-Px 780

$form = New-Object System.Windows.Forms.Form
$form.Text = "Ally Update All v$AppVersion"
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Font
$form.Size = New-Object System.Drawing.Size((Scale-Px 900), $script:collapsedHeight)
$form.MinimumSize = New-Object System.Drawing.Size((Scale-Px 740), (Scale-Px 540))
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$form.Padding = New-Object System.Windows.Forms.Padding((Scale-Px 14))

$iconPath = Join-Path $PSScriptRoot 'icon.ico'
if (Test-Path $iconPath) {
    $form.Icon = New-Object System.Drawing.Icon($iconPath)
}

$layout = New-Object System.Windows.Forms.TableLayoutPanel
$layout.Dock = 'Fill'
$layout.ColumnCount = 1
$layout.RowCount = 8
[void]$layout.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
for ($r = 0; $r -lt 7; $r++) {
    [void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
}
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$form.Controls.Add($layout)

# Row 0: Header
$headerPanel = New-Object System.Windows.Forms.TableLayoutPanel
$headerPanel.AutoSize = $true
$headerPanel.Dock = 'Top'
$headerPanel.ColumnCount = 1
$headerPanel.RowCount = 2
$headerPanel.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 8))
[void]$headerPanel.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
[void]$headerPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))
[void]$headerPanel.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))

$title = New-Object System.Windows.Forms.Label
$title.Text = 'ROG Xbox Ally - update everything in one place'
$title.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
$title.AutoSize = $true
$title.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 2))
$headerPanel.Controls.Add($title, 0, 0)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = "Windows Update, Microsoft Store apps and the ASUS BIOS check (v$AppVersion)."
$subtitle.AutoSize = $true
$headerPanel.Controls.Add($subtitle, 0, 1)
$layout.Controls.Add($headerPanel, 0, 0)

# Row 1: Primary buttons
$btnPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$btnPanel.AutoSize = $true
$btnPanel.WrapContents = $false
$btnPanel.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 10))

$btnCheck = New-Object System.Windows.Forms.Button
$btnCheck.Text = 'Check only'
$btnCheck.Size = New-Object System.Drawing.Size((Scale-Px 240), (Scale-Px 56))
$btnCheck.Margin = New-Object System.Windows.Forms.Padding(0, 0, (Scale-Px 12), 0)
$btnPanel.Controls.Add($btnCheck)

$btnUpdate = New-Object System.Windows.Forms.Button
$btnUpdate.Text = 'Update everything'
$btnUpdate.Size = New-Object System.Drawing.Size((Scale-Px 240), (Scale-Px 56))
$btnUpdate.Margin = New-Object System.Windows.Forms.Padding(0)
$btnPanel.Controls.Add($btnUpdate)
$layout.Controls.Add($btnPanel, 0, 1)

# Row 2: Status line
$status = New-Object System.Windows.Forms.Label
$status.Text = 'Ready.'
$status.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
$status.AutoSize = $true
$status.Dock = 'Fill'
$status.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 6))
$layout.Controls.Add($status, 0, 2)

# Row 3: Progress bar
$progress = New-Object System.Windows.Forms.ProgressBar
$progress.Dock = 'Fill'
$progress.Height = Scale-Px 18
$progress.MinimumSize = New-Object System.Drawing.Size(0, (Scale-Px 18))
$progress.Minimum = 0
$progress.Maximum = 5
$progress.Value = 0
$progress.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 10))
$layout.Controls.Add($progress, 0, 3)

# Row 4: Step rows (built in a loop so parsing and rows never disagree).
$script:StepNames = @(
    'Self-update check'
    'Windows Update'
    'Microsoft Store apps'
    'ASUS BIOS check'
    'Armoury Crate'
)
$stepsTable = New-Object System.Windows.Forms.TableLayoutPanel
$stepsTable.AutoSize = $true
$stepsTable.Dock = 'Fill'
$stepsTable.ColumnCount = 3
$stepsTable.RowCount = $script:StepNames.Count
$stepsTable.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 8))
[void]$stepsTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, (Scale-Px 185))))
[void]$stepsTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, (Scale-Px 225))))
[void]$stepsTable.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))

$script:stateLabels = @()
$script:nameLabels = @()
$script:detailLabels = @()
for ($i = 0; $i -lt $script:StepNames.Count; $i++) {
    [void]$stepsTable.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::AutoSize)))

    $stateLbl = New-Object System.Windows.Forms.Label
    $stateLbl.AutoSize = $true
    $stateLbl.Anchor = 'Left'
    $stateLbl.Margin = New-Object System.Windows.Forms.Padding(0, (Scale-Px 4), (Scale-Px 8), (Scale-Px 4))
    $stepsTable.Controls.Add($stateLbl, 0, $i)
    $script:stateLabels += $stateLbl

    $nameLbl = New-Object System.Windows.Forms.Label
    $nameLbl.Text = $script:StepNames[$i]
    $nameLbl.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $nameLbl.AutoSize = $true
    $nameLbl.Anchor = 'Left'
    $nameLbl.Margin = New-Object System.Windows.Forms.Padding(0, (Scale-Px 4), (Scale-Px 8), (Scale-Px 4))
    $stepsTable.Controls.Add($nameLbl, 1, $i)
    $script:nameLabels += $nameLbl

    $detailLbl = New-Object System.Windows.Forms.Label
    $detailLbl.AutoSize = $false
    $detailLbl.Height = Scale-Px 28
    $detailLbl.TextAlign = 'MiddleLeft'
    $detailLbl.AutoEllipsis = $true
    $detailLbl.Dock = 'Fill'
    $detailLbl.ForeColor = [System.Drawing.SystemColors]::GrayText
    $detailLbl.Margin = New-Object System.Windows.Forms.Padding(0, (Scale-Px 4), 0, (Scale-Px 4))
    $stepsTable.Controls.Add($detailLbl, 2, $i)
    $script:detailLabels += $detailLbl
}
$layout.Controls.Add($stepsTable, 0, 4)

# Row 5: Scrollable summary box (never clips multi-line summaries).
$summaryBox = New-Object System.Windows.Forms.TextBox
$summaryBox.Multiline = $true
$summaryBox.ReadOnly = $true
$summaryBox.WordWrap = $true
$summaryBox.BorderStyle = 'None'
$summaryBox.ScrollBars = 'Vertical'
$summaryBox.BackColor = $form.BackColor
$summaryBox.TabStop = $false
$summaryBox.Dock = 'Fill'
$summaryBox.Height = Scale-Px 92
$summaryBox.MinimumSize = New-Object System.Drawing.Size(0, (Scale-Px 92))
$summaryBox.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 8))
$layout.Controls.Add($summaryBox, 0, 5)

# Row 6: Secondary actions (touch-friendly 44px height)
$actionPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$actionPanel.AutoSize = $true
$actionPanel.WrapContents = $false
$actionPanel.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, (Scale-Px 8))

$btnDetails = New-Object System.Windows.Forms.Button
$btnDetails.Text = 'Show details'
$btnDetails.Size = New-Object System.Drawing.Size((Scale-Px 165), (Scale-Px 44))
$btnDetails.Margin = New-Object System.Windows.Forms.Padding(0, 0, (Scale-Px 12), 0)
$actionPanel.Controls.Add($btnDetails)

# Only ever visible on the end screen, and only when the finished run
# left a restart owed (Finish-Run decides, from Get-FinalSummary).
$btnRestart = New-Object System.Windows.Forms.Button
$btnRestart.Text = 'Restart now'
$btnRestart.Size = New-Object System.Drawing.Size((Scale-Px 180), (Scale-Px 44))
$btnRestart.Margin = New-Object System.Windows.Forms.Padding(0, 0, (Scale-Px 12), 0)
$btnRestart.Visible = $false
$actionPanel.Controls.Add($btnRestart)

# Visible only during the 30-second restart countdown so handheld users can
# cancel with one tap instead of opening Command Prompt for shutdown /a.
$btnCancelRestart = New-Object System.Windows.Forms.Button
$btnCancelRestart.Text = 'Cancel restart'
$btnCancelRestart.Size = New-Object System.Drawing.Size((Scale-Px 180), (Scale-Px 44))
$btnCancelRestart.Margin = New-Object System.Windows.Forms.Padding(0)
$btnCancelRestart.Visible = $false
$actionPanel.Controls.Add($btnCancelRestart)
$layout.Controls.Add($actionPanel, 0, 6)

# Row 7: Expandable raw log details pane
$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Vertical'
$logBox.Font = New-Object System.Drawing.Font('Consolas', 10)
$logBox.Dock = 'Fill'
$logBox.Visible = $false
$layout.Controls.Add($logBox, 0, 7)

# ------------------------------------------------------------- run state ----
$script:proc = $null
$script:outFile = $null
$script:errFile = $null
$script:outBytePos = [long]0
$script:errBytePos = [long]0
$script:outDecoder = [System.Text.Encoding]::UTF8.GetDecoder()
$script:errDecoder = [System.Text.Encoding]::UTF8.GetDecoder()
$script:outBuffer = ''
$script:errBuffer = ''

$script:stepState = @('Waiting', 'Waiting', 'Waiting', 'Waiting', 'Waiting')
$script:stepDetail = @('', '', '', '', '')
$script:currentStep = -1
$script:attentionItems = New-Object System.Collections.ArrayList
$script:problemCount = 0
$script:runReportOnly = $false
$script:engineReportOnly = $false
$script:firstRun = $false
$script:rebootNeeded = $false
$script:rebootPreExisting = $false
$script:summarySeen = $false
$script:biosNewer = ''
$script:biosOutcome = 'None'
$script:restartSecondsLeft = 0
$script:defaultActivity = @(
    'Checking for a newer AllyUpdateAll...'
    'Working on Windows Update...'
    'Working on app updates...'
    'Checking the BIOS...'
    'Opening Armoury Crate...'
)
$script:detailsShown = $false

$symWaiting = [string][char]0x25CB
$symRunning = [string][char]0x25CF
$symDone = [string][char]0x2713

function Set-StepRow {
    param([int]$Index)

    $state = $script:stepState[$Index]
    if ($state -eq 'Waiting') {
        $script:stateLabels[$Index].Text = "$symWaiting Waiting"
        $script:stateLabels[$Index].ForeColor = [System.Drawing.SystemColors]::GrayText
    }
    elseif ($state -eq 'Running') {
        $script:stateLabels[$Index].Text = "$symRunning Running..."
        $script:stateLabels[$Index].ForeColor = [System.Drawing.SystemColors]::ControlText
    }
    elseif ($state -eq 'Done') {
        $script:stateLabels[$Index].Text = "$symDone Done"
        $script:stateLabels[$Index].ForeColor = [System.Drawing.Color]::DarkGreen
    }
    else {
        $script:stateLabels[$Index].Text = '! Needs attention'
        $script:stateLabels[$Index].ForeColor = [System.Drawing.Color]::Firebrick
    }
    $script:detailLabels[$Index].Text = $script:stepDetail[$Index]

    $doneCount = 0
    foreach ($s in $script:stepState) {
        if ($s -eq 'Done' -or $s -eq 'Attention') { $doneCount++ }
    }
    $progress.Value = $doneCount
}

function Set-RunStatus {
    param([string]$Activity)

    if ($script:currentStep -ge 0) {
        $status.Text = '{0} (step {1} of 5)' -f $Activity, ($script:currentStep + 1)
    }
    else {
        $status.Text = $Activity
    }
}

function Add-Attention {
    param([string]$Text)

    if ($Text -and -not $script:attentionItems.Contains($Text)) {
        [void]$script:attentionItems.Add($Text)
    }
}

function Complete-RunningStep {
    if ($script:currentStep -ge 0 -and $script:stepState[$script:currentStep] -eq 'Running') {
        $script:stepState[$script:currentStep] = 'Done'
        Set-StepRow $script:currentStep
    }
}

function Remove-TempLogs {
    foreach ($path in @($script:outFile, $script:errFile)) {
        if ($path -and (Test-Path $path)) {
            Remove-Item -Path $path -Force -ErrorAction SilentlyContinue
        }
    }
    $script:outFile = $null
    $script:errFile = $null
}

function Apply-LogInfo {
    param([pscustomobject]$Info)

    if ($Info.SetFlag) {
        switch ($Info.SetFlag) {
            'BiosNewer'      { $script:biosNewer = $Info.FlagText }
            'BiosSkippedGui' { $script:biosOutcome = 'SkippedGui' }
            'BiosNoAc'       { $script:biosOutcome = 'NoAc' }
            'BiosRan'        { $script:biosOutcome = 'Ran' }
            'BiosCancelled'  { $script:biosOutcome = 'Cancelled' }
        }
    }

    switch ($Info.Kind) {
        'Start' {
            $n = $Info.Step
            if ($script:currentStep -ge 0 -and $script:currentStep -ne $n -and
                $script:stepState[$script:currentStep] -eq 'Running') {
                $script:stepState[$script:currentStep] = 'Done'
                Set-StepRow $script:currentStep
            }
            if ($n -gt 0 -and $script:stepState[0] -eq 'Running') {
                $script:stepState[0] = 'Done'
                Set-StepRow 0
            }
            $script:currentStep = $n
            if ($script:stepState[$n] -ne 'Attention') { $script:stepState[$n] = 'Running' }
            Set-StepRow $n
            $act = $Info.Activity
            if (-not $act) { $act = $script:defaultActivity[$n] }
            Set-RunStatus $act
        }
        'Activity' {
            $n = $Info.Step
            if ($n -ge 0) {
                if ($script:stepState[$n] -eq 'Waiting') {
                    $script:stepState[$n] = 'Running'
                    $script:currentStep = $n
                }
                if ($Info.Detail) { $script:stepDetail[$n] = $Info.Detail }
                Set-StepRow $n
            }
            if ($Info.Activity) { Set-RunStatus $Info.Activity }
        }
        'Done' {
            $n = $Info.Step
            if ($n -ge 0) {
                if ($script:stepState[$n] -ne 'Attention') { $script:stepState[$n] = 'Done' }
                if ($Info.Detail) { $script:stepDetail[$n] = $Info.Detail }
                Set-StepRow $n
            }
        }
        'Note' {
            $n = $Info.Step
            if ($n -ge 0 -and $Info.Detail) {
                $script:stepDetail[$n] = $Info.Detail
                Set-StepRow $n
            }
            if ($Info.Attention) { Add-Attention $Info.Attention }
        }
        'Problem' {
            $n = $Info.Step
            if ($n -ge 0) {
                $script:stepState[$n] = 'Attention'
                if ($Info.Detail) { $script:stepDetail[$n] = $Info.Detail }
                Set-StepRow $n
            }
            $script:problemCount++
            if ($Info.Attention) { Add-Attention $Info.Attention }
        }
        'Flag' {
            switch ($Info.Flag) {
                'ReportOnly'        { $script:engineReportOnly = $true }
                'FirstRun'          { $script:engineReportOnly = $true; $script:firstRun = $true }
                'Reboot'            { $script:rebootNeeded = $true }
                'RebootPreExisting' { $script:rebootPreExisting = $true }
                'Summary'           { $script:summarySeen = $true; Complete-RunningStep }
            }
        }
    }
}

function Reset-RunState {
    $script:stepState = @('Waiting', 'Waiting', 'Waiting', 'Waiting', 'Waiting')
    $script:stepDetail = @('', '', '', '', '')
    $script:currentStep = -1
    $script:attentionItems = New-Object System.Collections.ArrayList
    $script:problemCount = 0
    $script:engineReportOnly = $false
    $script:firstRun = $false
    $script:rebootNeeded = $false
    $script:rebootPreExisting = $false
    $script:summarySeen = $false
    $btnRestart.Visible = $false
    $btnCancelRestart.Visible = $false
    $script:biosNewer = ''
    $script:biosOutcome = 'None'
    $script:outBytePos = [long]0
    $script:errBytePos = [long]0
    $script:outDecoder = [System.Text.Encoding]::UTF8.GetDecoder()
    $script:errDecoder = [System.Text.Encoding]::UTF8.GetDecoder()
    $script:outBuffer = ''
    $script:errBuffer = ''
    $summaryBox.Text = ''
    for ($i = 0; $i -lt $script:stepState.Count; $i++) { Set-StepRow $i }
}

function Finish-Run {
    param([object]$ExitCode)

    for ($i = 0; $i -lt $script:stepState.Count; $i++) {
        if ($script:stepState[$i] -eq 'Running') {
            $script:stepState[$i] = 'Done'
            Set-StepRow $i
        }
        elseif ($script:stepState[$i] -eq 'Waiting') {
            if ($script:summarySeen) {
                # The run reached its summary, so a step still waiting was
                # skipped silently (for example self-update on a relaunch).
                $script:stepState[$i] = 'Done'
            }
            else {
                $script:stepDetail[$i] = 'Not reached'
            }
            Set-StepRow $i
        }
    }

    $reportOnly = $script:runReportOnly -or $script:engineReportOnly
    $summary = Get-FinalSummary -ExitCode $ExitCode `
        -AttentionItems @($script:attentionItems) -ProblemCount $script:problemCount `
        -ReportOnly $reportOnly -FirstRun $script:firstRun `
        -RebootNeeded $script:rebootNeeded -RebootPreExisting $script:rebootPreExisting `
        -BiosNewer $script:biosNewer `
        -BiosOutcome $script:biosOutcome
    $status.Text = $summary.Headline
    $btnRestart.Visible = [bool]$summary.ShowRestart
    $btnRestart.Enabled = $true
    if ($summary.Lines.Count -gt 0) {
        $summaryBox.Text = ($summary.Lines | ForEach-Object { '- ' + $_ }) -join "`r`n"
    }
    else {
        $summaryBox.Text = ''
    }
}

# ------------------------------------------------------------- run logic ----
function Read-NewText {
    # Incrementally reads only newly appended bytes using a stateful UTF-8
    # decoder so polling stays O(new bytes) and split multibyte characters at
    # chunk boundaries are never corrupted.
    param(
        [string]$Path,
        [ref]$BytePos,
        [System.Text.Decoder]$Decoder
    )
    if (-not $Path -or -not (Test-Path $Path)) { return '' }
    try {
        # Share ReadWrite so reading never fights the child still writing.
        $stream = New-Object System.IO.FileStream($Path, 'Open', 'Read', 'ReadWrite')
        try {
            if ($stream.Length -le $BytePos.Value) { return '' }
            $readStart = $BytePos.Value
            $toRead = [int]([math]::Min($stream.Length - $readStart, 1048576))
            [void]$stream.Seek($readStart, 'Begin')
            $bytes = New-Object byte[] $toRead
            $read = $stream.Read($bytes, 0, $toRead)
            if ($read -le 0) { return '' }
            $BytePos.Value += $read
            $charCount = $Decoder.GetCharCount($bytes, 0, $read, $false)
            $chars = New-Object char[] $charCount
            [void]$Decoder.GetChars($bytes, 0, $read, $chars, 0, $false)
            $text = -join $chars
            if ($readStart -eq 0 -and $text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) {
                $text = $text.Substring(1)
            }
            return $text
        }
        finally { $stream.Dispose() }
    }
    catch { return '' }
}

function Add-StreamText {
    param([string]$Stream, [string]$Text)

    if ($Stream -eq 'out') { $buffer = $script:outBuffer } else { $buffer = $script:errBuffer }
    $result = Get-CompleteLines -Buffer $buffer -NewText $Text
    if ($Stream -eq 'out') { $script:outBuffer = $result.Buffer } else { $script:errBuffer = $result.Buffer }

    foreach ($line in $result.Lines) {
        # Lines arrive without line breaks (Get-CompleteLines strips
        # them), so every line is re-terminated with CRLF, the only
        # break a Windows text box renders reliably.
        $logBox.AppendText($line + "`r`n")
        $info = Get-LogLineInfo -Line $line
        if ($info) { Apply-LogInfo -Info $info }
    }
}

function Update-LogPane {
    param([switch]$DrainAll)
    $maxChunks = if ($DrainAll) { 256 } else { 8 }
    for ($c = 0; $c -lt $maxChunks; $c++) {
        $newOut = Read-NewText -Path $script:outFile -BytePos ([ref]$script:outBytePos) -Decoder $script:outDecoder
        $newErr = Read-NewText -Path $script:errFile -BytePos ([ref]$script:errBytePos) -Decoder $script:errDecoder
        if ($newOut) { Add-StreamText -Stream 'out' -Text $newOut }
        if ($newErr) { Add-StreamText -Stream 'err' -Text $newErr }
        if (-not $newOut -and -not $newErr) { break }
    }
}

function Flush-LineBuffers {
    # Flush any remaining trailing decoder bytes and partial lines without a
    # terminating newline.
    $emptyBytes = [byte[]]@()
    foreach ($which in @('out', 'err')) {
        $decoder = if ($which -eq 'out') { $script:outDecoder } else { $script:errDecoder }
        $tailCount = $decoder.GetCharCount($emptyBytes, 0, 0, $true)
        $tailText = ''
        if ($tailCount -gt 0) {
            $tailChars = New-Object char[] $tailCount
            [void]$decoder.GetChars($emptyBytes, 0, 0, $tailChars, 0, $true)
            $tailText = -join $tailChars
        }
        $buffer = if ($which -eq 'out') { $script:outBuffer } else { $script:errBuffer }
        $combined = $buffer + $tailText
        if ($combined.Length -gt 0) {
            $flushed = Get-CompleteLines -Buffer '' -NewText ($combined + "`n")
            foreach ($line in $flushed.Lines) {
                if ($line.Trim().Length -gt 0) {
                    $logBox.AppendText($line + "`r`n")
                    $info = Get-LogLineInfo -Line $line
                    if ($info) { Apply-LogInfo -Info $info }
                }
            }
        }
    }
    $script:outBuffer = ''
    $script:errBuffer = ''
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 400

$timer.Add_Tick({
    Update-LogPane
    if ($script:proc -and $script:proc.HasExited) {
        Update-LogPane -DrainAll
        Flush-LineBuffers
        $timer.Stop()
        $btnCheck.Enabled = $true
        $btnUpdate.Enabled = $true
        # A process object from Start-Process -PassThru can report
        # HasExited before its ExitCode is readable (it comes back $null,
        # which used to print as a blank code). WaitForExit latches the
        # final state, so the code is there when we read it; if it still
        # is not, say so instead of showing a blank.
        $exitCode = $null
        try {
            $script:proc.WaitForExit()
            $exitCode = $script:proc.ExitCode
        }
        catch { $exitCode = $null }
        Finish-Run -ExitCode $exitCode
        Remove-TempLogs
        $script:proc = $null
    }
})

function Start-AllyRun {
    param([string[]]$ExtraArgs, [string]$StatusText)

    Remove-TempLogs
    $btnCheck.Enabled = $false
    $btnUpdate.Enabled = $false
    Reset-RunState
    $script:runReportOnly = ($ExtraArgs -contains '-ReportOnly')
    $status.Text = $StatusText
    $logBox.Clear()
    $stamp = Get-Date -Format 'yyyyMMddHHmmss'
    $script:outFile = Join-Path $env:TEMP ("AllyUpdateAll-gui-{0}.log" -f $stamp)
    $script:errFile = Join-Path $env:TEMP ("AllyUpdateAll-gui-{0}.err.log" -f $stamp)

    # -NonInteractive: the core script runs hidden here, so it must never
    # stop at a typed prompt nobody can see or answer.
    $argList = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', "`"$coreScript`"", '-NonInteractive'
    ) + $ExtraArgs

    try {
        $script:proc = Start-Process powershell.exe -ArgumentList $argList `
            -RedirectStandardOutput $script:outFile -RedirectStandardError $script:errFile `
            -WindowStyle Hidden -PassThru
        $timer.Start()
    }
    catch {
        $script:proc = $null
        Remove-TempLogs
        $btnCheck.Enabled = $true
        $btnUpdate.Enabled = $true
        $status.Text = 'Could not start the updater.'
        $logBox.AppendText("Failed to start AllyUpdateAll.ps1: $($_.Exception.Message)`r`n")
    }
}

$btnCheck.Add_Click({ Start-AllyRun -ExtraArgs @('-ReportOnly') -StatusText 'Checking...' })
$btnUpdate.Add_Click({ Start-AllyRun -ExtraArgs @() -StatusText 'Updating...' })

# Keep the window open during the 30-second countdown so handheld users can
# cancel directly with one tap on "Cancel restart" instead of needing a
# keyboard to run shutdown /a.
$countdownTimer = New-Object System.Windows.Forms.Timer
$countdownTimer.Interval = 1000
$countdownTimer.Add_Tick({
    $script:restartSecondsLeft--
    if ($script:restartSecondsLeft -le 0) {
        $countdownTimer.Stop()
        $form.Close()
        return
    }
    $status.Text = "Restarting in $($script:restartSecondsLeft) seconds. Tap Cancel restart to stop."
})

$btnRestart.Add_Click({
    $choice = [System.Windows.Forms.MessageBox]::Show(
        'Restart the Ally now? Anything unsaved in other apps will be lost.',
        "Ally Update All v$AppVersion", 'YesNo', 'Warning')
    if ($choice -ne 'Yes') { return }
    $btnRestart.Enabled = $false
    $btnCheck.Enabled = $false
    $btnUpdate.Enabled = $false
    $status.Text = 'Restarting in 30 seconds. Tap Cancel restart to stop.'
    $form.Refresh()
    try {
        & shutdown.exe /r /t 30 /c 'AllyUpdateAll is restarting the Ally to finish updates. To cancel, run: shutdown /a' | Out-Null
        $sdCode = $LASTEXITCODE
    }
    catch {
        $sdCode = 1
    }
    if ($sdCode -ne 0) {
        $status.Text = 'The restart could not be started. Restart from the Start menu instead.'
        $btnRestart.Enabled = $true
        $btnCheck.Enabled = $true
        $btnUpdate.Enabled = $true
        return
    }
    $btnRestart.Visible = $false
    $btnCancelRestart.Visible = $true
    $btnCancelRestart.Enabled = $true
    $script:restartSecondsLeft = 30
    $countdownTimer.Start()
})

$btnCancelRestart.Add_Click({
    $countdownTimer.Stop()
    try {
        & shutdown.exe /a | Out-Null
        $abortCode = $LASTEXITCODE
    }
    catch {
        $abortCode = 1
    }
    $btnCancelRestart.Visible = $false
    $btnRestart.Visible = $true
    $btnRestart.Enabled = $true
    $btnCheck.Enabled = $true
    $btnUpdate.Enabled = $true
    if ($abortCode -eq 0) {
        $status.Text = 'Restart cancelled.'
    }
    else {
        $status.Text = 'Could not cancel the scheduled restart. Run shutdown /a in Command Prompt if needed.'
    }
})

$btnDetails.Add_Click({
    if ($script:detailsShown) {
        if ($form.Height -gt $script:collapsedHeight) { $script:expandedHeight = $form.Height }
        $script:detailsShown = $false
        $logBox.Visible = $false
        $btnDetails.Text = 'Show details'
        $form.Height = $script:collapsedHeight
    }
    else {
        $script:detailsShown = $true
        $logBox.Visible = $true
        $btnDetails.Text = 'Hide details'
        $form.Height = $script:expandedHeight
    }
})

for ($i = 0; $i -lt $script:stepState.Count; $i++) { Set-StepRow $i }

$form.Add_FormClosing({
    param($sender, $e)
    if ($script:proc -and -not $script:proc.HasExited) {
        $extraWarning = ''
        if ($script:currentStep -eq 1 -or $script:currentStep -eq 3) {
            $extraWarning = "`r`n`r`nWindows Update or a BIOS step is active; interrupting it may leave an update unfinished."
        }
        $choice = [System.Windows.Forms.MessageBox]::Show(
            "An update run is still going. Closing now stops it mid-run.$extraWarning`r`n`r`nClose anyway?",
            "Ally Update All v$AppVersion", 'YesNo', 'Warning')
        if ($choice -ne 'Yes') {
            $e.Cancel = $true
            return
        }
        $timer.Stop()
        # Kill the whole tree, not just the shell, so winget and friends
        # are not left running unseen.
        & taskkill.exe /PID $script:proc.Id /T /F | Out-Null
    }
    $timer.Stop()
    $countdownTimer.Stop()
    Remove-TempLogs
})

try {
    [void]$form.ShowDialog()
}
finally {
    $timer.Dispose()
    $countdownTimer.Dispose()
    $form.Dispose()
}
