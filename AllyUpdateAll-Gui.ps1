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
    a 30-second countdown that shutdown /a can cancel. A check-only run
    only ever offers it for a restart that was already pending; it
    installed nothing, so it never asks to restart for its own work.

    The step states come from reading the updater's own log lines as they
    stream in; the mapping lives in Get-LogLineInfo below and changes
    nothing about how the updater itself runs.

    AllyUpdateAll.ps1 must sit in the same folder as this file.
    The window re-launches itself as administrator if needed.
#>

$ErrorActionPreference = 'Stop'

# ------------------------------------------------------------ elevation -----
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`""
    )
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$coreScript = Join-Path $PSScriptRoot 'AllyUpdateAll.ps1'
if (-not (Test-Path $coreScript)) {
    [System.Windows.Forms.MessageBox]::Show(
        "AllyUpdateAll.ps1 was not found next to the GUI ($PSScriptRoot). Put both files in the same folder.",
        'Ally Update All', 'OK', 'Error') | Out-Null
    exit 1
}

# ------------------------------------------- log parsing (pure functions) -
# These three functions turn the updater's streamed output into step states
# and plain-English summaries. They touch no controls, so they can be
# exercised on their own with sample log lines.

function Get-CompleteLines {
    # Splits streamed text into whole lines. Streamed chunks can end
    # mid-line, so whatever is left over comes back in Buffer and the
    # caller feeds it in again with the next chunk. Carriage returns are
    # dropped: the caller re-adds proper CRLF when it shows a line.
    param([string]$Buffer, [string]$NewText)

    $text = ($Buffer + $NewText).Replace("`r", '')
    $parts = $text.Split("`n")
    $lines = @()
    if ($parts.Count -gt 1) { $lines = $parts[0..($parts.Count - 2)] }
    if ($text.EndsWith("`n")) {
        return [pscustomobject]@{ Lines = @($lines); Buffer = '' }
    }
    return [pscustomobject]@{ Lines = @($lines); Buffer = $parts[$parts.Count - 1] }
}

function Get-LogLineInfo {
    # Reads one updater log line and says what it means for the step list.
    # Returns $null for lines that change nothing, otherwise an object:
    #   Step     - 0 self-update, 1 Windows Update, 2 Store apps,
    #              3 BIOS check, 4 Armoury Crate; -1 when not step-bound
    #   Kind     - Start, Activity, Done, Note, Problem or Flag
    #   Detail   - short text for the step's row (Done, Note, Problem)
    #   Activity - plain-English "what is happening now" (Start, Activity)
    #   Attention- plain-English problem for the end-of-run summary
    #   Flag     - run-wide flag name (Kind Flag): ReportOnly, FirstRun,
    #              Reboot, RebootPreExisting, Summary, Problems, EngineDone
    #   SetFlag  - side flag any kind can carry: BiosNewer (FlagText is
    #              the version), BiosSkippedGui, BiosNoAc, BiosRan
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
    if ($s -match '^Done\. Log saved to') {
        $info.Kind = 'Flag'; $info.Flag = 'EngineDone'; return $info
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
    if ($s -match '^Downloading\.\.\.$') {
        $info.Step = 1; $info.Kind = 'Activity'; $info.Activity = 'Downloading Windows updates...'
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
        else {
            $info.Detail = "Installed $($Matches[1]) of $($Matches[2])"
        }
        return $info
    }
    if ($s -match '^Install result code: (\d+)') {
        $code = [int]$Matches[1]
        $info.Step = 1
        if ($code -eq 2 -or $code -eq 3) {
            $info.Kind = 'Note'; $info.Detail = 'Installed'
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
    if ($s -match '^Installed BIOS string:') {
        if ($s -match 'RC73YA\.(\d+)') {
            $info.Step = 3; $info.Kind = 'Note'; $info.Detail = "Installed: $($Matches[1])"
            return $info
        }
        return $null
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
    if ($s -match '^The downloaded BIOS package failed its SHA-256 check') {
        $info.Step = 3; $info.Kind = 'Problem'; $info.Detail = 'Download failed its safety check'
        $info.Attention = 'A BIOS download did not pass its safety check, so it was not run. Nothing was changed.'
        return $info
    }
    if ($s -match '^Could not find a direct download link') {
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
            $lines += "A newer BIOS ($BiosNewer) was downloaded but not installed: firmware needs a deliberate yes, not a background run. It is saved in Downloads\AllyUpdateAll, ready to run while the Ally is plugged in."
        }
        elseif ($BiosOutcome -eq 'NoAc') {
            $lines += "A newer BIOS ($BiosNewer) was downloaded but not run, because the Ally was not plugged in. Plug in, then run it from Downloads\AllyUpdateAll."
        }
        elseif ($ReportOnly -and $BiosOutcome -eq 'None') {
            $lines += "A newer BIOS ($BiosNewer) is available. A full update run will offer to install it."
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

# ---------------------------------------------------------------- form ------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Ally Update All'
$form.Size = New-Object System.Drawing.Size(880, 520)
$form.MinimumSize = New-Object System.Drawing.Size(720, 520)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object System.Drawing.Font('Segoe UI', 11)

$iconPath = Join-Path $PSScriptRoot 'icon.ico'
if (Test-Path $iconPath) {
    $form.Icon = New-Object System.Drawing.Icon($iconPath)
}

$title = New-Object System.Windows.Forms.Label
$title.Text = 'ROG Xbox Ally - update everything in one place'
$title.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(16, 14)
$form.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = 'Windows Update, Microsoft Store apps and the ASUS BIOS check.'
$subtitle.AutoSize = $true
$subtitle.Location = New-Object System.Drawing.Point(16, 48)
$form.Controls.Add($subtitle)

$btnCheck = New-Object System.Windows.Forms.Button
$btnCheck.Text = 'Check only'
$btnCheck.Size = New-Object System.Drawing.Size(240, 56)
$btnCheck.Location = New-Object System.Drawing.Point(16, 84)
$form.Controls.Add($btnCheck)

$btnUpdate = New-Object System.Windows.Forms.Button
$btnUpdate.Text = 'Update everything'
$btnUpdate.Size = New-Object System.Drawing.Size(240, 56)
$btnUpdate.Location = New-Object System.Drawing.Point(272, 84)
$form.Controls.Add($btnUpdate)

$status = New-Object System.Windows.Forms.Label
$status.Text = 'Ready.'
$status.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
$status.Location = New-Object System.Drawing.Point(16, 150)
$status.Size = New-Object System.Drawing.Size(832, 30)
$status.Anchor = 'Top,Left,Right'
$form.Controls.Add($status)

$progress = New-Object System.Windows.Forms.ProgressBar
$progress.Location = New-Object System.Drawing.Point(16, 188)
$progress.Size = New-Object System.Drawing.Size(832, 16)
$progress.Anchor = 'Top,Left,Right'
$progress.Minimum = 0
$progress.Maximum = 5
$progress.Value = 0
$form.Controls.Add($progress)

# Step rows: state, name, detail. Built in a loop so the parsing code and
# the rows can never disagree about how many steps there are.
$script:StepNames = @(
    'Self-update check'
    'Windows Update'
    'Microsoft Store apps'
    'ASUS BIOS check'
    'Armoury Crate'
)
$script:stateLabels = @()
$script:nameLabels = @()
$script:detailLabels = @()
for ($i = 0; $i -lt $script:StepNames.Count; $i++) {
    $y = 214 + ($i * 30)

    $stateLbl = New-Object System.Windows.Forms.Label
    $stateLbl.Location = New-Object System.Drawing.Point(16, $y)
    $stateLbl.Size = New-Object System.Drawing.Size(180, 26)
    $form.Controls.Add($stateLbl)
    $script:stateLabels += $stateLbl

    $nameLbl = New-Object System.Windows.Forms.Label
    $nameLbl.Text = $script:StepNames[$i]
    $nameLbl.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
    $nameLbl.Location = New-Object System.Drawing.Point(200, $y)
    $nameLbl.Size = New-Object System.Drawing.Size(230, 26)
    $form.Controls.Add($nameLbl)
    $script:nameLabels += $nameLbl

    $detailLbl = New-Object System.Windows.Forms.Label
    $detailLbl.Location = New-Object System.Drawing.Point(434, $y)
    $detailLbl.Size = New-Object System.Drawing.Size(414, 26)
    $detailLbl.Anchor = 'Top,Left,Right'
    $detailLbl.ForeColor = [System.Drawing.SystemColors]::GrayText
    $form.Controls.Add($detailLbl)
    $script:detailLabels += $detailLbl
}

$summaryLabel = New-Object System.Windows.Forms.Label
$summaryLabel.Location = New-Object System.Drawing.Point(16, 372)
$summaryLabel.Size = New-Object System.Drawing.Size(832, 54)
$summaryLabel.Anchor = 'Top,Left,Right'
$form.Controls.Add($summaryLabel)

$btnDetails = New-Object System.Windows.Forms.Button
$btnDetails.Text = 'Show details'
$btnDetails.Size = New-Object System.Drawing.Size(150, 32)
$btnDetails.Location = New-Object System.Drawing.Point(16, 434)
$form.Controls.Add($btnDetails)

# Only ever visible on the end screen, and only when the finished run
# left a restart owed (Finish-Run decides, from Get-FinalSummary).
$btnRestart = New-Object System.Windows.Forms.Button
$btnRestart.Text = 'Restart now'
$btnRestart.Size = New-Object System.Drawing.Size(170, 32)
$btnRestart.Location = New-Object System.Drawing.Point(182, 434)
$btnRestart.Visible = $false
$form.Controls.Add($btnRestart)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Vertical'
$logBox.Font = New-Object System.Drawing.Font('Consolas', 10)
$logBox.Location = New-Object System.Drawing.Point(16, 474)
$logBox.Size = New-Object System.Drawing.Size(832, 200)
$logBox.Anchor = 'Top,Bottom,Left,Right'
$logBox.Visible = $false
$form.Controls.Add($logBox)

# ------------------------------------------------------------- run state ----
$script:proc = $null
$script:outFile = $null
$script:errFile = $null
$script:readPos = 0
$script:errPos = 0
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
$script:defaultActivity = @(
    'Checking for a newer AllyUpdateAll...'
    'Working on Windows Update...'
    'Working on app updates...'
    'Checking the BIOS...'
    'Opening Armoury Crate...'
)
$script:detailsShown = $false
$script:collapsedHeight = 520
$script:expandedHeight = 720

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

function Apply-LogInfo {
    param([pscustomobject]$Info)

    if ($Info.SetFlag) {
        switch ($Info.SetFlag) {
            'BiosNewer'      { $script:biosNewer = $Info.FlagText }
            'BiosSkippedGui' { $script:biosOutcome = 'SkippedGui' }
            'BiosNoAc'       { $script:biosOutcome = 'NoAc' }
            'BiosRan'        { $script:biosOutcome = 'Ran' }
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
                'ReportOnly' { $script:engineReportOnly = $true }
                'FirstRun'   { $script:engineReportOnly = $true; $script:firstRun = $true }
                'Reboot'     { $script:rebootNeeded = $true }
                'RebootPreExisting' { $script:rebootPreExisting = $true }
                'Summary'    { $script:summarySeen = $true; Complete-RunningStep }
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
    $script:biosNewer = ''
    $script:biosOutcome = 'None'
    $script:outBuffer = ''
    $script:errBuffer = ''
    $summaryLabel.Text = ''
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
        $summaryLabel.Text = ($summary.Lines | ForEach-Object { '- ' + $_ }) -join "`r`n"
    }
    else {
        $summaryLabel.Text = ''
    }
}

# ------------------------------------------------------------- run logic ----
function Read-NewText {
    param([string]$Path, [ref]$Pos)
    if (-not $Path -or -not (Test-Path $Path)) { return '' }
    try {
        # Read the whole file each tick (it is only a log): the child writes
        # UTF-16, and re-reading lets .NET detect that from the BOM every
        # time, where seeking to a byte offset would garble later chunks.
        # Share ReadWrite so reading never fights the child still writing.
        $stream = New-Object System.IO.FileStream($Path, 'Open', 'Read', 'ReadWrite')
        try {
            $reader = New-Object System.IO.StreamReader($stream, $true)
            $text = $reader.ReadToEnd()
        }
        finally { $stream.Dispose() }
        if ($text.Length -le $Pos.Value) { return '' }
        $new = $text.Substring($Pos.Value)
        $Pos.Value = $text.Length
        return $new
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
    $newOut = Read-NewText -Path $script:outFile -Pos ([ref]$script:readPos)
    if ($newOut) { Add-StreamText -Stream 'out' -Text $newOut }
    $newErr = Read-NewText -Path $script:errFile -Pos ([ref]$script:errPos)
    if ($newErr) { Add-StreamText -Stream 'err' -Text $newErr }
}

function Flush-LineBuffers {
    # A run's last line may never get its newline; show and read it too.
    foreach ($which in @('out', 'err')) {
        if ($which -eq 'out') { $buffer = $script:outBuffer } else { $buffer = $script:errBuffer }
        $line = $buffer.Trim()
        if ($line) {
            $logBox.AppendText($line + "`r`n")
            $info = Get-LogLineInfo -Line $line
            if ($info) { Apply-LogInfo -Info $info }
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
        Update-LogPane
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
        $script:proc = $null
    }
})

function Start-AllyRun {
    param([string[]]$ExtraArgs, [string]$StatusText)

    $btnCheck.Enabled = $false
    $btnUpdate.Enabled = $false
    Reset-RunState
    $script:runReportOnly = ($ExtraArgs -contains '-ReportOnly')
    $status.Text = $StatusText
    $logBox.Clear()
    $script:readPos = 0
    $script:errPos = 0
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
        $btnCheck.Enabled = $true
        $btnUpdate.Enabled = $true
        $status.Text = 'Could not start the updater.'
        $logBox.AppendText("Failed to start AllyUpdateAll.ps1: $($_.Exception.Message)`r`n")
    }
}

$btnCheck.Add_Click({ Start-AllyRun -ExtraArgs @('-ReportOnly') -StatusText 'Checking...' })
$btnUpdate.Add_Click({ Start-AllyRun -ExtraArgs @() -StatusText 'Updating...' })

# One-shot timer that closes the window a few seconds after a restart
# has been set going, so the "how to cancel" note in the status line
# gets a moment on screen first. By then the countdown belongs to
# Windows (shutdown.exe), not to this window, so closing changes
# nothing about the restart itself.
$closeTimer = New-Object System.Windows.Forms.Timer
$closeTimer.Interval = 5000
$closeTimer.Add_Tick({
    $closeTimer.Stop()
    $form.Close()
})

$btnRestart.Add_Click({
    $choice = [System.Windows.Forms.MessageBox]::Show(
        'Restart the Ally now? Anything unsaved in other apps will be lost.',
        'Ally Update All', 'YesNo', 'Warning')
    if ($choice -ne 'Yes') { return }
    $btnRestart.Enabled = $false
    $btnCheck.Enabled = $false
    $btnUpdate.Enabled = $false
    $status.Text = 'Restarting in 30 seconds. To cancel, run shutdown /a in Command Prompt.'
    $form.Refresh()
    & shutdown.exe /r /t 30 /c 'AllyUpdateAll is restarting the Ally to finish updates. To cancel, run: shutdown /a' | Out-Null
    if ($LASTEXITCODE -ne 0) {
        $status.Text = 'The restart could not be started. Restart from the Start menu instead.'
        $btnRestart.Enabled = $true
        $btnCheck.Enabled = $true
        $btnUpdate.Enabled = $true
        return
    }
    $closeTimer.Start()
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
        $choice = [System.Windows.Forms.MessageBox]::Show(
            'An update run is still going. Closing now stops it mid-run. Close anyway?',
            'Ally Update All', 'YesNo', 'Warning')
        if ($choice -ne 'Yes') {
            $e.Cancel = $true
            return
        }
        # Kill the whole tree, not just the shell, so winget and friends
        # are not left running unseen.
        & taskkill.exe /PID $script:proc.Id /T /F | Out-Null
    }
})

[void]$form.ShowDialog()
