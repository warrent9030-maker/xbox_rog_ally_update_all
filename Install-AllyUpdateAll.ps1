<#
.SYNOPSIS
    Installs AllyUpdateAll as a Start Menu app called "Ally Update All".

.DESCRIPTION
    Copies AllyUpdateAll.ps1, AllyUpdateAll-Gui.ps1 and (when present)
    icon.ico to a permanent folder in your user profile, and creates a
    Start Menu shortcut that opens the GUI as administrator.

    Because the shortcut is a Start Menu app, it also shows up in the Xbox
    full screen experience under My Library > My apps, so you can launch the
    whole update run from the controller, one click, without dropping to the
    Windows desktop.

    Run it once from the folder you downloaded or cloned:
        powershell -ExecutionPolicy Bypass -File .\Install-AllyUpdateAll.ps1
#>

$ErrorActionPreference = 'Stop'

$installDir = Join-Path $env:USERPROFILE 'AllyUpdateAll'
$source     = Join-Path $PSScriptRoot 'AllyUpdateAll.ps1'
$target     = Join-Path $installDir 'AllyUpdateAll.ps1'
$guiSource  = Join-Path $PSScriptRoot 'AllyUpdateAll-Gui.ps1'
$guiTarget  = Join-Path $installDir 'AllyUpdateAll-Gui.ps1'

if (-not (Test-Path $source)) {
    Write-Host "AllyUpdateAll.ps1 was not found next to this installer ($source)." -ForegroundColor Red
    exit 1
}
if (-not (Test-Path $guiSource)) {
    Write-Host "AllyUpdateAll-Gui.ps1 was not found next to this installer ($guiSource)." -ForegroundColor Red
    exit 1
}

New-Item -ItemType Directory -Force -Path $installDir | Out-Null
Copy-Item -Path $source -Destination $target -Force
Copy-Item -Path $guiSource -Destination $guiTarget -Force
Write-Host "Copied the updater and its window to $installDir"

# Copy the icon too, when it sits next to this installer.
$iconSource = Join-Path $PSScriptRoot 'icon.ico'
$iconTarget = Join-Path $installDir 'icon.ico'
$hasIcon = Test-Path $iconSource
if ($hasIcon) {
    Copy-Item -Path $iconSource -Destination $iconTarget -Force
    Write-Host "Copied the icon to $iconTarget"
}

$programsDir = [Environment]::GetFolderPath('Programs')
$shortcutPath = Join-Path $programsDir 'Ally Update All.lnk'

$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$shortcut.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$guiTarget`""
$shortcut.WorkingDirectory = $installDir
if ($hasIcon) {
    $shortcut.IconLocation = "$iconTarget,0"
}
else {
    $shortcut.IconLocation = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe,0"
}
$shortcut.Description = 'Update everything on the ROG Xbox Ally: Windows Update, Store apps and ASUS BIOS check.'
$shortcut.Save()

# Set the "run as administrator" flag on the shortcut (byte 0x15, bit 0x20),
# so launching it from Start or from the Xbox My apps list goes straight to
# the admin prompt instead of failing on the parts that need elevation.
$bytes = [System.IO.File]::ReadAllBytes($shortcutPath)
$bytes[0x15] = $bytes[0x15] -bor 0x20
[System.IO.File]::WriteAllBytes($shortcutPath, $bytes)

Write-Host "Created the Start Menu app: $shortcutPath" -ForegroundColor Green
Write-Host ''
Write-Host 'Done. To use it:'
Write-Host '  - Desktop: open Start and choose "Ally Update All".'
Write-Host '  - Xbox full screen experience: Library button > My apps > "Ally Update All".'
Write-Host '  The first launch asks for admin rights (that prompt needs a tap or the touchscreen),'
Write-Host '  then the whole update run happens in one go.'
