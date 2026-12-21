<#
.SYNOPSIS
    Removes AllyUpdateAll's installed scripts and Start Menu shortcut.

.DESCRIPTION
    Deletes the "Ally Update All" Start Menu shortcut and the installed folder
    (%USERPROFILE%\AllyUpdateAll). Logs and downloaded BIOS files in
    %USERPROFILE%\Downloads\AllyUpdateAll are kept unless you confirm removal
    or pass -RemoveData.

.PARAMETER RemoveData
    Also delete %USERPROFILE%\Downloads\AllyUpdateAll (logs, first-run marker,
    and any downloaded BIOS installers).

.PARAMETER Yes
    Skip interactive confirmation prompts.
#>

[CmdletBinding()]
param(
    [switch]$RemoveData,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'

$installDir   = Join-Path $env:USERPROFILE 'AllyUpdateAll'
$workFolder   = Join-Path $env:USERPROFILE 'Downloads\AllyUpdateAll'
$programsDir  = [Environment]::GetFolderPath('Programs')
$shortcutPath = Join-Path $programsDir 'Ally Update All.lnk'

if (-not $Yes) {
    $answer = Read-Host 'Remove Ally Update All shortcut and installed scripts? Type Y to continue'
    if ($answer -ne 'Y' -and $answer -ne 'y') {
        Write-Host 'Cancelled. Nothing was removed.'
        exit 0
    }
}

if (Test-Path $shortcutPath) {
    Remove-Item -Path $shortcutPath -Force
    Write-Host "Removed shortcut: $shortcutPath" -ForegroundColor Green
}
else {
    Write-Host 'Start Menu shortcut was not present.'
}

if (Test-Path $installDir) {
    Remove-Item -Path $installDir -Recurse -Force
    Write-Host "Removed install folder: $installDir" -ForegroundColor Green
}
else {
    Write-Host 'Install folder was not present.'
}

if (Test-Path $workFolder) {
    $deleteData = [bool]$RemoveData
    if (-not $deleteData -and -not $Yes) {
        $dataAnswer = Read-Host "Also remove logs and downloads in $workFolder? Type Y to delete"
        $deleteData = ($dataAnswer -eq 'Y' -or $dataAnswer -eq 'y')
    }
    if ($deleteData) {
        Remove-Item -Path $workFolder -Recurse -Force
        Write-Host "Removed data folder: $workFolder" -ForegroundColor Green
    }
    else {
        Write-Host "Kept logs and downloads in $workFolder"
    }
}

Write-Host 'Uninstall complete.' -ForegroundColor Green
