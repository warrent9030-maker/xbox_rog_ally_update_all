<#
.SYNOPSIS
    AllyUpdateAll GUI - a simple window for AllyUpdateAll.ps1.

.DESCRIPTION
    Big buttons, made for a handheld screen and a controller-driven desktop:
      - "Check only" runs AllyUpdateAll.ps1 -ReportOnly and shows what is pending.
      - "Update everything" runs the full update (the first ever run is still
        report only, that safety behaviour lives in AllyUpdateAll.ps1 itself).
    Output from the updater streams into the log pane in this window.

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

# ---------------------------------------------------------------- form ------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Ally Update All'
$form.Size = New-Object System.Drawing.Size(880, 620)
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
$status.AutoSize = $true
$status.Location = New-Object System.Drawing.Point(528, 100)
$form.Controls.Add($status)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ReadOnly = $true
$logBox.ScrollBars = 'Vertical'
$logBox.Font = New-Object System.Drawing.Font('Consolas', 10)
$logBox.Location = New-Object System.Drawing.Point(16, 156)
$logBox.Size = New-Object System.Drawing.Size(832, 408)
$logBox.Anchor = 'Top,Bottom,Left,Right'
$form.Controls.Add($logBox)

# ------------------------------------------------------------- run logic ----
$script:proc = $null
$script:outFile = $null
$script:readPos = 0

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 400

$timer.Add_Tick({
    if ($script:outFile -and (Test-Path $script:outFile)) {
        $text = [System.IO.File]::ReadAllText($script:outFile)
        if ($text.Length -gt $script:readPos) {
            $logBox.AppendText($text.Substring($script:readPos))
            $script:readPos = $text.Length
        }
    }
    if ($script:proc -and $script:proc.HasExited) {
        $timer.Stop()
        $btnCheck.Enabled = $true
        $btnUpdate.Enabled = $true
        if ($script:proc.ExitCode -eq 0) {
            $status.Text = 'Finished.'
        }
        else {
            $status.Text = "Finished with errors (exit code $($script:proc.ExitCode)). See the log."
        }
        $script:proc = $null
    }
})

function Start-AllyRun {
    param([string[]]$ExtraArgs, [string]$StatusText)

    $btnCheck.Enabled = $false
    $btnUpdate.Enabled = $false
    $status.Text = $StatusText
    $logBox.Clear()
    $script:readPos = 0
    $script:outFile = Join-Path $env:TEMP ("AllyUpdateAll-gui-{0}.log" -f (Get-Date -Format 'yyyyMMddHHmmss'))

    $argList = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', "`"$coreScript`""
    ) + $ExtraArgs

    $script:proc = Start-Process powershell.exe -ArgumentList $argList `
        -RedirectStandardOutput $script:outFile -WindowStyle Hidden -PassThru
    $timer.Start()
}

$btnCheck.Add_Click({ Start-AllyRun -ExtraArgs @('-ReportOnly') -StatusText 'Checking...' })
$btnUpdate.Add_Click({ Start-AllyRun -ExtraArgs @() -StatusText 'Updating...' })

$form.Add_FormClosing({
    if ($script:proc -and -not $script:proc.HasExited) {
        $script:proc.Kill()
    }
})

[void]$form.ShowDialog()
