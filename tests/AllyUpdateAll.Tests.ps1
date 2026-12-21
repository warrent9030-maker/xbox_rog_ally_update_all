BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'AllyUpdateAll-Gui.ps1') -FunctionsOnly
}

Describe 'Get-CompleteLines' {
    It 'handles CRLF and LF line endings and preserves trailing remainder' {
        $r = Get-CompleteLines -Buffer '' -NewText "Line 1`r`nLine 2`nPartial"
        $r.Lines | Should -Be @('Line 1', 'Line 2')
        $r.Buffer | Should -Be 'Partial'
    }

    It 'handles CRLF split across chunk boundaries' {
        $r1 = Get-CompleteLines -Buffer '' -NewText "Hello`r"
        $r1.Lines | Should -Be @()
        $r1.Buffer | Should -Be "Hello`r"

        $r2 = Get-CompleteLines -Buffer $r1.Buffer -NewText "`nWorld`r`n"
        $r2.Lines | Should -Be @('Hello', 'World')
        $r2.Buffer | Should -Be ''
    }

    It 'collapses carriage-return progress updates and strips ANSI codes' {
        $esc = [char]0x1B
        $raw = "${esc}[32m10%`r50%`r100%${esc}[0m`r`nDone`n"
        $r = Get-CompleteLines -Buffer '' -NewText $raw
        $r.Lines | Should -Be @('100%', 'Done')
        $r.Buffer | Should -Be ''
    }

    It 'preserves intentional empty lines' {
        $r = Get-CompleteLines -Buffer '' -NewText "A`n`nB`n"
        $r.Lines | Should -Be @('A', '', 'B')
        $r.Buffer | Should -Be ''
    }
}

Describe 'Get-LogLineInfo' {
    It 'parses section headers and summary flag' {
        $s = Get-LogLineInfo '[12:00:00] Step 2 of 4: Microsoft Store and app updates (winget)'
        $s.Step | Should -Be 2
        $s.Kind | Should -Be 'Start'

        $sum = Get-LogLineInfo '[12:05:00] Summary'
        $sum.Kind | Should -Be 'Flag'
        $sum.Flag | Should -Be 'Summary'
    }

    It 'maps Windows Update download, user-input, and SucceededWithErrors warnings' {
        $dl = Get-LogLineInfo '[12:01:00] 2 update(s) failed to download.'
        $dl.Step | Should -Be 1
        $dl.Kind | Should -Be 'Problem'

        $dlErr = Get-LogLineInfo '[12:01:01] Windows Update download failed: boom'
        $dlErr.Step | Should -Be 1
        $dlErr.Kind | Should -Be 'Problem'

        $ui = Get-LogLineInfo '[12:01:02] Skipping update that requires user input: Foo.'
        $ui.Step | Should -Be 1
        $ui.Kind | Should -Be 'Problem'

        $warn = Get-LogLineInfo '[12:02:00] Install result code: 3 (2 = succeeded, 3 = succeeded with errors)'
        $warn.Step | Should -Be 1
        $warn.Kind | Should -Be 'Problem'
        $warn.Detail | Should -Be 'Finished with warnings'

        $ok = Get-LogLineInfo '[12:02:00] Install result code: 2 (2 = succeeded, 3 = succeeded with errors)'
        $ok.Kind | Should -Be 'Note'
        $ok.Detail | Should -Be 'Installed'
    }

    It 'maps winget no-applicable-upgrade cleanly' {
        $w = Get-LogLineInfo '[12:02:30] winget: nothing applicable to upgrade.'
        $w.Step | Should -Be 2
        $w.Kind | Should -Be 'Note'
        $w.Detail | Should -Be 'Up to date'
    }

    It 'parses BIOS version strings across Ally models' {
        $b1 = Get-LogLineInfo '[12:03:00] Installed BIOS string: RC73YA.312 (released 12/01/2026)'
        $b1.Step | Should -Be 3
        $b1.Detail | Should -Be 'Installed: 312'

        $b2 = Get-LogLineInfo '[12:03:00] Installed BIOS string: RC71L.405 (released 12/01/2026)'
        $b2.Step | Should -Be 3
        $b2.Detail | Should -Be 'Installed: 405'
    }

    It 'flags BIOS URL, SHA-256, and Authenticode verification failures and cancellations' {
        (Get-LogLineInfo '[12:03:01] Could not parse the installed BIOS version from X.').Kind | Should -Be 'Problem'
        (Get-LogLineInfo '[12:03:02] The download link found (https://x) does not match RC73YA on dlcdnets.asus.com as an .exe, so it will not be downloaded automatically.').Kind | Should -Be 'Problem'
        (Get-LogLineInfo '[12:03:03] The ASUS API reply did not include a valid SHA-256 for this BIOS package. It will not be run.').Kind | Should -Be 'Problem'
        (Get-LogLineInfo '[12:03:04] The downloaded BIOS package failed its Authenticode signature check (status: NotSigned). It will not be run.').Kind | Should -Be 'Problem'

        $cancel = Get-LogLineInfo '[12:03:05] BIOS installer exited without completing (exit code 1223).'
        $cancel.SetFlag | Should -Be 'BiosCancelled'
    }

    It 'tracks per-update Windows Update progress and warnings' {
        $p = Get-LogLineInfo '[12:01:30] Installing update 2 of 4: Cumulative Update for Windows 11 Version 24H2 for x64-based Systems...'
        $p.Step | Should -Be 1
        $p.Kind | Should -Be 'Activity'
        $p.Detail | Should -Match '^Installing 2 of 4:'

        $w = Get-LogLineInfo '[12:01:55] Installed update 2 of 4 (result: SucceededWithErrors).'
        $w.Detail | Should -Be 'Update 2 of 4 had warnings'
    }
}

Describe 'Get-FinalSummary' {
    It 'never offers restart on a check-only run for run-owed reboot, only pre-existing' {
        $s1 = Get-FinalSummary -ExitCode 0 -AttentionItems @() -ProblemCount 0 `
            -ReportOnly $true -FirstRun $false -RebootNeeded $true -RebootPreExisting $false `
            -BiosNewer '' -BiosOutcome 'None'
        $s1.ShowRestart | Should -Be $false

        $s2 = Get-FinalSummary -ExitCode 0 -AttentionItems @() -ProblemCount 0 `
            -ReportOnly $true -FirstRun $false -RebootNeeded $false -RebootPreExisting $true `
            -BiosNewer '' -BiosOutcome 'None'
        $s2.ShowRestart | Should -Be $true
    }

    It 'uses GUI-accurate text for report-only newer BIOS and cancelled BIOS runs' {
        $s1 = Get-FinalSummary -ExitCode 0 -AttentionItems @() -ProblemCount 0 `
            -ReportOnly $true -FirstRun $false -RebootNeeded $false -RebootPreExisting $false `
            -BiosNewer '315' -BiosOutcome 'None'
        ($s1.Lines -join ' ') | Should -Match 'Update everything will download it'

        $s2 = Get-FinalSummary -ExitCode 0 -AttentionItems @() -ProblemCount 0 `
            -ReportOnly $false -FirstRun $false -RebootNeeded $false -RebootPreExisting $false `
            -BiosNewer '315' -BiosOutcome 'Cancelled'
        ($s2.Lines -join ' ') | Should -Match 'exited before completing'
    }
}

Describe 'Repository metadata and engine contract' {
    It 'keeps version.txt, script versions, and update-manifest.json in sync' {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $verTxt = (Get-Content (Join-Path $repoRoot 'version.txt') -Raw).Trim()
        $engine = Get-Content (Join-Path $repoRoot 'AllyUpdateAll.ps1') -Raw
        $gui = Get-Content (Join-Path $repoRoot 'AllyUpdateAll-Gui.ps1') -Raw
        $manifest = Get-Content (Join-Path $repoRoot 'update-manifest.json') -Raw | ConvertFrom-Json

        $engine | Should -Match ("(?m)^\`$ScriptVersion\s*=\s*'{0}'" -f [regex]::Escape($verTxt))
        $gui | Should -Match ("(?m)^\`$AppVersion\s*=\s*'{0}'" -f [regex]::Escape($verTxt))
        $manifest.version | Should -Be $verTxt

        foreach ($name in @('AllyUpdateAll.ps1', 'AllyUpdateAll-Gui.ps1')) {
            $expected = [string]$manifest.files.$name.sha256
            $actual = (Get-FileHash (Join-Path $repoRoot $name) -Algorithm SHA256).Hash
            $actual | Should -Be $expected
        }
    }
}
