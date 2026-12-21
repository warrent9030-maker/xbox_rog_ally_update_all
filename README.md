# AllyUpdateAll

One script that updates a **ROG Xbox Ally (2025, RC73YA)** in all the places
ASUS and Microsoft scatter its updates, because no existing tool covers all
three:

1. **Windows Update** - OS updates plus any driver and firmware updates
   Windows offers, installed through the Windows Update Agent API. Updates
   install one at a time with per-update error isolation, a log line before
   and after each, download-failure tracking, and progress heartbeats every
   couple of minutes (with a safety timeout so a stuck job cannot hang
   forever). App updates stream through line by line as winget produces them,
   with ANSI codes and carriage-return progress frames cleaned up.
2. **Microsoft Store apps** - via `winget upgrade --all` (without
   `--include-unknown`, so packages with unreadable versions do not trigger
   spurious failures or reinstalls), which covers the Xbox app, Game Bar and
   Armoury Crate itself. Known "nothing applicable to upgrade" exit codes are
   treated as up to date rather than errors, and stderr is captured in the log.
3. **ASUS BIOS** - the script reads the installed BIOS version, asks ASUS's
   support service for this model, and downloads the official
   "BIOS Update for Windows" package if a newer one exists.
4. **Armoury Crate SE** - opened at the end for anything only it delivers
   (for example MCU firmware).

It comes with a simple DPI-aware window (`AllyUpdateAll-Gui.ps1`): two big
buttons, **Check only** and **Update everything**, a step list (self-update
check, Windows Update, Microsoft Store apps, ASUS BIOS check, Armoury Crate)
with a plain state per step, a progress bar, a plain-English status line, and
a scrollable summary box so multi-line notices are never clipped. During the
Windows Update step the row shows which update is installing ("Installing 2 of
4: ...") and the status line keeps moving while a download or install is under
way. If a finished run leaves a restart owed, the window offers a
**Restart now** button: it asks once, then starts a 30-second countdown while
keeping the window open with a one-tap **Cancel restart** button (which runs
`shutdown /a` for you—no keyboard needed). That covers restarts the run's own
updates need, and restarts that were already pending before the run started
(the script checks the Windows servicing keys for that before it changes
anything). A **Check only** run only ever offers the button for the
already-pending kind, never for updates it did not install. The updater's full
output still streams incrementally into a log pane behind a **Show details**
button, and temporary GUI capture files in `%TEMP%` are deleted automatically
when the run finishes or closes. The installer points the app shortcut at the
window, so launching **Ally Update All** opens the GUI, not a console.

## Self-update

Every full run first checks GitHub for the latest commit on `main`
(report-only runs skip it, so a check really does change nothing). If
`update-manifest.json` from that exact immutable commit reports a newer
version than the one installed, the run downloads `AllyUpdateAll.ps1` and
`AllyUpdateAll-Gui.ps1` from that same commit SHA (avoiding CDN version skew),
verifies each file against its SHA-256 checksum in `update-manifest.json`
(fail-closed), replaces them as a verified set, and rolls back from `.bak`
backups (removing any newly created files) if anything fails partway. It then
carries on with the new version (when launched from the GUI it finishes the
current run and the new version takes effect from the next run). If GitHub is
unreachable or verification fails, the run carries on with the version it has.
Use `-SkipSelfUpdate` to turn the check off.

> Note: commit-pinned SHA-256 verification prevents CDN skew and corrupted or
> truncated downloads. It does not substitute for Authenticode signing if the
> upstream GitHub repository itself were ever compromised.

`Install-AllyUpdateAll.ps1` is not overwritten by self-update (it is only used
once to install the app). When publishing a new version, update `version.txt`,
`$ScriptVersion`, `$AppVersion`, and regenerate `update-manifest.json` with
the SHA-256 hashes of `AllyUpdateAll.ps1` and `AllyUpdateAll-Gui.ps1`.

## Safety

- A BIOS update is **never** run silently. The script asks first, and refuses
  to run the installer unless the Ally is plugged into AC power. The only
  exception is if you deliberately pass `-AutoFirmware` on the command line,
  and even that is refused when the script is running non-interactively (for
  example from the GUI).
- Downloaded BIOS packages must come over `https://` from
  `dlcdnets.asus.com`, match the configured model tag (`$ModelTag`) as an
  `.exe`, pass a **mandatory** SHA-256 check against the hash ASUS publishes
  (missing or mismatched hashes fail closed), and carry a valid `ASUSTeK`
  Authenticode signature. Unverified downloads are deleted automatically.
- Everything the ASUS step downloads comes from `dlcdnets.asus.com`, the
  official ASUS download host, linked from the model's own support page.
- Every run writes a timestamped log to `Downloads\AllyUpdateAll\`.
- Windows Updates that require interactive user input are skipped with a
  warning so hidden GUI runs cannot hang waiting for an invisible prompt.

## One-click from the Xbox apps list (recommended)

Run the installer once:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-AllyUpdateAll.ps1
```

It copies the updater to `AllyUpdateAll` in your user profile (the app icon
is built into the installer, so a plain GitHub download gets it too), warns
before downgrading a newer self-updated install (pass `-Force` to override),
and creates a Start Menu app called **Ally Update All**, set to run as
administrator. Because it is a Start Menu app, it also appears in the Xbox full
screen experience under **My Library > My apps**, so the whole update run is
one controller click from the Xbox home screen. The only manual touch is the
Windows admin prompt on launch, which needs a tap.

To uninstall later:

```powershell
powershell -ExecutionPolicy Bypass -File .\Uninstall-AllyUpdateAll.ps1
```

Add `-RemoveData` if you also want to delete `Downloads\AllyUpdateAll` (logs,
first-run marker, and downloaded BIOS installers).

## How to run

The **first run is always report only**: the script lists what would be
updated and changes nothing, then drops a marker file so every run after
that does the full update. Use `-ForceFull` if you ever want to skip the
safety run (doing so also records the marker once the Windows Update search
succeeds).

To look without updating at any time:

```powershell
powershell -ExecutionPolicy Bypass -File .\AllyUpdateAll.ps1 -ReportOnly
```

Normal run (it re-launches itself as administrator):

```powershell
powershell -ExecutionPolicy Bypass -File .\AllyUpdateAll.ps1
```

Optional: `-AutoFirmware` skips the "run the BIOS installer?" prompt. AC power
and verification checks are still required. Not recommended.

## Tests and CI

GitHub Actions (`.github/workflows/ci.yml`) parses every `.ps1` file with the
PowerShell AST parser, checks pure-ASCII encoding, verifies `version.txt` and
`update-manifest.json` SHA-256 hashes, runs `PSScriptAnalyzer`, and runs the
Pester unit tests in `tests/AllyUpdateAll.Tests.ps1` (which dot-source
`AllyUpdateAll-Gui.ps1 -FunctionsOnly` without launching the GUI).

## Notes and limits

- Built for the ROG Xbox Ally RC73YA. For another Ally model, change
  `$ModelName`, `$ModelTag`, `$AsusBiosUrl`, and `$AsusBiosApiUrl` near the
  top of `AllyUpdateAll.ps1` (the GUI reads the BIOS build number generically
  from the logged BIOS string).
- The BIOS check uses the same ASUS support API the support page loads its
  BIOS list from (the page's HTML no longer contains the list at all). If
  ASUS changes that service, the check reports that it could not read the
  latest version and points you at Armoury Crate's Update Center instead of
  guessing.
- MCU and other small firmware packages that ASUS only ships through Armoury
  Crate still need step 4. Tip: while you are in there, turn on
  **Automatic Essential Update** in Update Center so those mostly do
  themselves in future.
- Untested on real hardware as of 21 Dec 2026. The first run is report only
  automatically (a **Check only** run counts), so **Update everything** does
  the real thing from the second run on.
- From the GUI the script runs non-interactively: it never stops at a typed
  prompt. A downloaded BIOS installer is left for you to run deliberately
  (plugged in), and a needed restart is offered as a button in the window,
  never done automatically.
