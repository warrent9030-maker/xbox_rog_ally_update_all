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
$script:errFile = $null
$script:readPos = 0
$script:errPos = 0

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

function Update-LogPane {
    $newOut = Read-NewText -Path $script:outFile -Pos ([ref]$script:readPos)
    if ($newOut) { $logBox.AppendText($newOut) }
    $newErr = Read-NewText -Path $script:errFile -Pos ([ref]$script:errPos)
    if ($newErr) { $logBox.AppendText($newErr) }
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 400

$timer.Add_Tick({
    Update-LogPane
    if ($script:proc -and $script:proc.HasExited) {
        Update-LogPane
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
        if ($null -eq $exitCode) {
            $status.Text = 'Finished (the exit code could not be read). See the log.'
        }
        elseif ($exitCode -eq 0) {
            $status.Text = 'Finished.'
        }
        else {
            $status.Text = "Finished with errors (exit code $exitCode). See the log."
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
