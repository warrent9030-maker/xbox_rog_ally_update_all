# AllyUpdateAll

One script that updates a **ROG Xbox Ally (2025, RC73YA)** in all the places
ASUS and Microsoft scatter its updates, because no existing tool covers all
three:

1. **Windows Update** - OS updates plus any driver and firmware updates
   Windows offers, installed through the Windows Update Agent API. Updates
   install one at a time with a log line before and after each, and the
   download and install waits report progress every couple of minutes, so
   a long step never sits silent looking hung. App updates stream through
   line by line as winget produces them, for the same reason.
2. **Microsoft Store apps** - via `winget upgrade --all`, which covers the
   Xbox app, Game Bar and Armoury Crate itself.
3. **ASUS BIOS** - the script reads the installed BIOS version, asks ASUS's
   support service for this model, and downloads the official
   "BIOS Update for Windows" package if a newer one exists.
4. **Armoury Crate SE** - opened at the end for anything only it delivers
   (for example MCU firmware).

It comes with a simple window (`AllyUpdateAll-Gui.ps1`): two big buttons,
**Check only** and **Update everything**, a step list (self-update check,
Windows Update, Microsoft Store apps, ASUS BIOS check, Armoury Crate) with
a plain state per step, a progress bar and a plain-English status and
summary, so a run can be followed at a glance. During the Windows Update
step the row shows which update is installing ("Installing 2 of 4: ...")
and the status line keeps moving while a download or install is under
way. If a finished run leaves a restart owed, the window offers a
**Restart now** button: it asks once, then restarts after a 30-second
countdown that `shutdown /a` can cancel. That covers restarts the run's
own updates need, and restarts that were already pending before the
run started (the script checks the Windows servicing keys for that
before it changes anything). A **Check only** run only ever offers the
button for the already-pending kind, never for updates it did not
install. The updater's full output
still streams into a log pane behind a **Show details** button for when
the details matter. The installer points the app shortcut at the window,
so launching **Ally Update All** opens the GUI, not a console.

## Self-update

Every full run first checks this repository's `version.txt` (report-only
runs skip it, so a check really does change nothing). If a newer version of
AllyUpdateAll has been published, the run downloads the three scripts from
GitHub, replaces them as a set with each copy verified, and rolls back from
the `.bak` backups if anything fails partway, so the installed set is never
a mix of old and new. It then carries on with the new version (when launched
from the GUI it finishes the current run and the new version takes effect
from the next run). If GitHub is unreachable, the run just carries on with
the version it has. Use `-SkipSelfUpdate` to turn the check off.

## Safety

- A BIOS update is **never** run silently. The script asks first, and refuses
  to run the installer unless the Ally is plugged into AC power. The only
  exception is if you deliberately pass `-AutoFirmware` on the command line,
  and even that is refused when the script is running non-interactively (for
  example from the GUI). The downloaded package also has to mention this
  model or the detected BIOS version before the script will touch it, and
  its SHA-256 has to match the value ASUS publishes for it.
- Everything the ASUS step downloads comes from `dlcdnets.asus.com`, the
  official ASUS download host, linked from the model's own support page.
- Every run writes a timestamped log to `Downloads\AllyUpdateAll\`.

## One-click from the Xbox apps list (recommended)

Run the installer once:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-AllyUpdateAll.ps1
```

It copies the updater to `AllyUpdateAll` in your user profile (the app icon
is built into the installer, so a plain GitHub download gets it too) and
creates a
Start Menu app called **Ally Update All**, set to run as administrator.
Because it is a Start Menu app, it also appears in the Xbox full screen
experience under **My Library > My apps**, so the whole update run is one
controller click from the Xbox home screen. The only manual touch is the
Windows admin prompt on launch, which needs a tap.

## How to run

The **first run is always report only**: the script lists what would be
updated and changes nothing, then drops a marker file so every run after
that does the full update. Use `-ForceFull` if you ever want to skip the
safety run.

To look without updating at any time:

```powershell
powershell -ExecutionPolicy Bypass -File .\AllyUpdateAll.ps1 -ReportOnly
```

Normal run (it re-launches itself as administrator):

```powershell
powershell -ExecutionPolicy Bypass -File .\AllyUpdateAll.ps1
```

Optional: `-AutoFirmware` skips the "run the BIOS installer?" prompt. AC power
is still required. Not recommended.

## Notes and limits

- Built for the ROG Xbox Ally RC73YA. For another Ally model, change
  `$AsusBiosUrl`, the model IDs in `$AsusBiosApiUrl` (and `$ModelName`) near
  the top of the script.
- The BIOS check uses the same ASUS support API the support page loads its
  BIOS list from (the page's HTML no longer contains the list at all). If
  ASUS changes that service, the check reports that it could not read the
  latest version and points you at Armoury Crate's Update Center instead of
  guessing.
- MCU and other small firmware packages that ASUS only ships through Armoury
  Crate still need step 4. Tip: while you are in there, turn on
  **Automatic Essential Update** in Update Center so those mostly do
  themselves in future.
- Untested on real hardware as of 19 Dec 2026. The first run is report only
  automatically (a **Check only** run counts), so **Update everything** does
  the real thing from the second run on.
- From the GUI the script runs non-interactively: it never stops at a typed
  prompt. A downloaded BIOS installer is left for you to run deliberately
  (plugged in), and a needed restart is offered as a button in the window,
  never done automatically.
