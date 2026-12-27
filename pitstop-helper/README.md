# PitStop helper

Runs customer preflight and auto-fix for Drummond One straight on PitStop Server, with no Switch flow. Chris chose this
on 2026-11-24, because Switch allows only one Designer connection at a time.

## How it works

The helper runs on switch03 (PitStop Server 26.03). Every 20 seconds it asks the portal for the next file, over outbound
HTTPS only. For each file it:

1. Downloads it.
2. Runs `PitStopServerCLI.exe` on it with the preflight profile. A fix job runs the action list first, then the profile. When the portal names PitStop Server's own
   action lists for the job (`fixes`, F-1552), those run instead, found by name in PitStop Server's library.
3. Posts back three things: PitStop's JSON report, the fixed PDF (fix jobs only) and PNG previews of the first pages.

The portal already reads the JSON report with `summariseReport()` in `src/switch.js`, so the customer screens stay the
same. No port, share, firewall or Switch change is needed.

## Portal API (to build in wavelength-dashboard)

| Call | What it does |
|---|---|
| `GET /api/pitstop/next` | `204` when nothing waits. Otherwise `{ id, name, mode: "check" \| "fix" \| "tool", tool?, file }`, where `file` is a download URL. Each poll sends `X-Helper-Tools` (the tools set up in `config.json`) |
| `GET /api/pitstop/helper-script` | The current helper script, for `-SelfUpdate` |
| `GET <file>` | The file's bytes |
| `POST /api/pitstop/result?id=…` | Multipart: `status` (`ok` or `error`), `message`, `report` (JSON), `fixed` (PDF), `preview1..4` (PNG), `pages` (one letter per page: `c` color, `k` black only, `w` empty) |

Every call sends `Authorization: Bearer <PITSTOP_HELPER_SECRET>`.

## Setup on switch03 (one time, elevated PowerShell)

Steps 1 and 2 change nothing. Steps 3 and 4 need Chris's go.

1. Copy this folder to switch03.
2. Run the check, and paste its output back into the thread:
   `powershell -ExecutionPolicy Bypass -File .\Install-PitStopHelper.ps1 -Check`
   It shows the CLI version, the standard profiles and action lists, a test run, and whether the portal is reachable.
3. Install: `powershell -ExecutionPolicy Bypass -File .\Install-PitStopHelper.ps1 -Install`
   With no `-Profile` or `-ActionList`, it uses Enfocus's Generic Press profile and the Convert all RGB to CMYK action
   list. Both ship with PitStop Server.
   It asks for the portal secret (the person installing types it), stores it encrypted for that machine only, and adds
   the scheduled task "Drummond PitStop helper". The task runs as SYSTEM at startup.
4. Later, when the custom "Drummond Portal Preflight" profile and "Drummond Portal Auto-fix" action list are built in
   PitStop Pro on switch03 (specs in `../switch-packages/`), run `-Install` again with their paths.

To undo everything: `-Remove`.

## Client file tools (F-1494, F-1499)

The portal's file tools that need PitStop (print-ready PDF/X-4, grayscale, one color) run action lists named in
`config.json` under `tools`, for example:

```json
"tools": {
  "printready": ["C:\\ProgramData\\DrummondPitStopHelper\\tools\\printready.eal"],
  "grayscale": ["C:\\ProgramData\\DrummondPitStopHelper\\tools\\grayscale.eal"],
  "onecolor": ["C:\\ProgramData\\DrummondPitStopHelper\\tools\\onecolor.eal"]
}
```

EPS and PostScript files become PDFs with Ghostscript (F-1505) when `config.json` has `"ghostscript"`, the path to
`gswin64c.exe` (already on switch03). Ghostscript runs with `-dSAFER`. The helper then reports tool `topdf`.

With the same `"ghostscript"` setting the helper also reports tool `seps` (F-2157): Ghostscript's `tiffsep` device
writes one 36 dpi gray plate a color for the first 6 pages (PackBits TIFFs, at most 48), sent back as `plate1`..`plateN`
with `plateinfo1`..`plateinfoN` = `page|plate name`. The portal draws the plates and the ink total in the browser.

The same setting also adds two tools (check them with `Test-FileTools.ps1`):

- `outline` (F-5450): all type becomes shapes; page boxes, spot colors, overprint and picture resolution are kept, and the
  copy is checked against the profile. A font that isn't in the file would be swapped for one of Ghostscript's own, so
  such a file is refused. So is a page whose crop box cuts into its bleed: Ghostscript leaves out art past the crop.
- `small` (F-5451): a copy to email, in screen colors with pictures at 150 ppi, cut at the trim. It isn't checked.

A changed file over 40 MB (config `bigFromMB`) is sent to the portal in parts (`/api/pitstop/big`, F-5453); one result
carries at most 60 MB. While InDesign works on a package the helper keeps checking other files, and takes the PDF when it's
ready, within 15 minutes (F-5454).

The helper always reports tool `flatten` (F-2301), which needs only the CLI: the file's transparency is flattened
(raster/vector balance 75, vectors 1200 ppi, gradients 300 ppi; config `flatten` changes them) and the copy is checked
against the profile. Config `"noFlatten": true` stops offering it.

Also needing only the CLI (each with a config switch to stop offering it):

- `jpeg` (F-2304, `noJpeg`): proof pictures, JPEG, RGB, cut at the trim, 1600 px wide (`jpegWidth`), first 12 pages,
  posted as `picture1`..`picture12`. The file isn't changed or checked again.
- `tiff` (F-2306, `noTiff`): a TIFF the customer sent is made into a PDF by the helper (Windows' image reader, every
  page up to 100, CMYK kept as CMYK, gray as gray, else RGB; size from the image's own resolution, 96 dpi when none;
  ICC profiles and alpha dropped), then checked like any PDF. Pages are read and written one at a time; a page over
  300 MB of pixels (`tiffMaxPageMB`) or a file over 1,500 MB (`tiffMaxTotalMB`) is refused before its pixels are read.
  `Test-ImagePdf.ps1` checks the PDF writer and both caps without PitStop. PitStop's own image input refuses TIFF (library error 3035).
- `gwg` (F-2305): the file checked against the Ghent Workgroup sheetfed CMYK profile instead of ours. Offered only when
  the profile is found: config `gwgProfile` (full path), else the newest `GWG…Sheet…CMYK` `.ppp` under PitStop Server's
  `Resources\PDF Profiles` (config `stockProfiles`). Read only.

Every check, fix and tool run also writes PitStop's PDF report (F-2303), posted as `reportpdf` (config
`reportTemplate` for a custom report template; `"noReportPdf": true` turns it off).

The portal offers a tool only after the helper reports it. The lists are PitStop Server's stock lists, named by path
(read only), or new lists kept in the helper's own `tools` folder; existing PitStop resources are never changed.

## InDesign exporter (D320 c, F-1504)

A raw InDesign file with no PDF is made into PDF/X-4 by desktop InDesign on switch03 (Drummond allocates a dedicated
Creative Cloud license to each server). InDesign can't run as SYSTEM, so the same script runs a second time with
`-InDesign` in the signed-in session, as the scheduled task "Drummond InDesign export" (at logon, that user, only when
signed in). That task isn't elevated, so it can't read the helper's folder, and it never gets the portal secret.

The exporter's account is set in `config.json` as `"indesignUser"` (installer `-InDesignUser`); only SYSTEM and
Administrators can change it. When the task runs as any other account, or the setting is missing, the exporter is off
and the helper logs why.

The PitStop helper (SYSTEM) takes the InDesign jobs from the portal itself, on a second lane named "indesign" that it
opens only while the exporter is alive, and hands each one over through `C:\ProgramData\DrummondInDesignExport`:

| Path | The exporter's user may | Contents |
|---|---|---|
| root, `settings.json`, `PitStopHelper.ps1` | read | The exporter's settings and its copy of the script; the task runs this copy |
| `stage\<id>` | read | The PitStop helper builds each job here, then moves it into `in` in one step |
| `in\<id>` | read | `input.src` (the package or .indd) and `job.json`; the exporter copies them to `work\<id>` |
| `out\<id>` | add and change what it adds | `output.pdf`, then `result.json` (`why` is empty, or a sentence for the customer) |
| `work\` | add and change what it adds | The exporter's work folders, `indesign.log` and `alive.txt` (touched every 5 seconds) |

SYSTEM owns the folder and each part has its own protected permission list: SYSTEM and Administrators full, the
exporter's user as in the table. The user can only read `in`. It can't delete or replace `out` or `work`, and each holds a
`.keep` file it can't remove, so neither can be emptied and turned into a junction. The PitStop helper checks the whole folder on every
poll; one that isn't exactly as it set it up (someone made it first, a list changed, a `.keep` is gone) is moved aside
and never used, and a new one is made with its permissions in the same call. SYSTEM writes and removes only its own
`stage\<id>` and `in\<id>`, never `out\<id>` (the exporter removes that once `in\<id>` is gone), and reads the exporter's
`result.json` and `output.pdf` through one handle that never follows a junction, symlink or hard link. The exporter opens the InDesign file from the package (links and fonts from its Links and Document fonts
folders), stops with a message when any link or font is missing and exports with the preset in `"indesignPreset"`
(default `[PDF/X-4:2008]`); the PitStop helper then checks the PDF with the PitStop profile like any other file.

The task runs at the normal (not elevated) level, so it can use the InDesign someone has open (D327 b). It opens the
customer's document without a window, never touches other open documents, puts back the settings it changes, closes
its document without saving, and quits only an InDesign it started itself, once no document is open.

When the exporter goes quiet, the PitStop helper starts its task again: after 5 minutes when the task isn't running,
after 20 when it says it is (a long export is quiet too). Tries are 10, 20, 40, then 60 minutes apart, and `helper.log`
gets the task's state and last result each time. To keep the exporter off, disable its task; a disabled task is left
alone. `Test-ExporterRestart.ps1` checks these rules with stand-ins, and changes nothing on the machine.

## Standard fixes (F-1552, F-1553)
With `AUTOFIX_LISTS_ENABLED` on in the portal, a fix job carries `fixes`: names of PitStop Server's own action lists, in
order, picked from what the original's check found. The helper indexes `*.eal` files under config `stockActionLists`
(default `C:\Program Files\Enfocus\Enfocus PitStop Server 26\Resources\Action Lists`) by file name, runs those it
finds, logs any it can't, and posts the names it ran as `applied` (joined by `|`). With none found, config `actionList`
runs as before. Nothing in PitStop Server's library or Switch's flows is changed.

Drummond One's own copies of action lists go in `D1-Library` beside the script (config `library` names another
folder; F-2302, D630). A list found there by name wins over the stock library. Copy lists into it; never point it at
a folder a live hot folder or Switch flow uses.

## Processing method (F-2300, D630)
Every CLI run uses `ProcessingMethod` `EnforceInternal`: the CLI processes the file itself and never hands it to
PitStop Server's own queue, so Drummond One work stays out of the production hot folders. Config `processingMethod`
can name another method for a test; the helper logs it when it isn't `EnforceInternal`.

## Updating the helper

`powershell -ExecutionPolicy Bypass -File .\PitStopHelper.ps1 -SelfUpdate` downloads the script from the portal,
keeps the old copy as `PitStopHelper.ps1.before-update` and restarts the task.

Automatic updates (F-1561, D635): when the portal serves a different script, each helper (test and live) fetches it
on an empty poll and runs it only if it carries a signature from the release key. GitHub makes that signature when the
script reaches master (`.github/workflows/sign-helper.yml`, secret `HELPER_SIGNING_KEY`, published to the
`helper-signatures` branch); the portal copy carries it in the `X-Helper-Signed-At` and `X-Helper-Signature` headers.
The public key is `$releaseKey` in the script. A copy signed before the running one is refused, and a failed check
waits an hour. `"autoUpdate": false` in config.json turns it off. A new key means a new `$releaseKey` and one manual
`-SelfUpdate`.

## Files on switch03

Everything lives in `C:\ProgramData\DrummondPitStopHelper` (SYSTEM and Administrators only):

| File | Contents |
|---|---|
| `config.json` | Settings |
| `secret.bin` | The portal secret, encrypted with machine-scope DPAPI |
| `helper.log` | The log, rolled over at 5 MB |
| `work\` | One folder per job, deleted when the job is done |

## Checked on switch03 (2026-11-24)

- The CLI is `C:\Program Files\Enfocus\Enfocus PitStop Server 26\PitStopServerCLI.exe`, 26.03 Build 1664209.
- The JSON report has `preflightReport.errors.preflightReportItem[].message`, which `summariseReport()` reads as it is.
- Checking and rendering images in one CLI run fails with error 103, so previews are a second run.
- switch03 reaches the test portal over HTTPS.

## Color comparison (D1350, OI-1880)

`Compare-CmykSource.ps1` shows how far the CMYK from SWOP v2, the setting in most Switch flows, is from the CMYK our house
profile makes. It works on copies of up to 20 PDFs in a new folder, and doesn't use the helper, its settings or its tasks:

```
powershell -NoProfile -ExecutionPolicy Bypass -File Compare-CmykSource.ps1 -From <folder of PDFs> -Work <new folder>
```

`results.csv` in the work folder has one line per file: the share of inked area that changed by more than 2%, the average and
99th percentile ink difference, and the heaviest ink with each profile. Delete the work folder when done.

## Live helper (D631 a)

A second helper serves the live site (app.drummond.com) beside the test one. In an elevated PowerShell on switch03:

```
powershell -NoProfile -ExecutionPolicy Bypass -File C:\ProgramData\DrummondPitStopHelper\PitStopHelper.ps1 -InstallLive
```

It copies the script and `config.json` to `C:\ProgramData\DrummondPitStopHelperLive` with `portalUrl`
`https://app.drummond.com`, makes its own live key and pairs it with the live site (`POST /api/pitstop/enroll`; the site keeps
only its hash and shows a pairing code here, which Chris approves; nothing is copied or typed; `-TypeLiveSecret` asks for
the live Worker's `PITSTOP_HELPER_SECRET` instead), stores the key with machine DPAPI, and adds the task `Drummond PitStop helper (live)` (SYSTEM, at startup, restarts on
failure). The live copy has its own secret, work folder and log, and uses the test helper's `D1-Library`. InDesign jobs
stay with the test helper (`indesignUser` is left out). `-SelfUpdate` on the test copy also updates the live copy and
restarts both tasks. The live folder is used only while it is owned by SYSTEM or Administrators with a protected
list naming no one else; otherwise `-InstallLive` moves it aside and makes a new one, and `-SelfUpdate` leaves the live
copy alone (`Test-LiveFolder.ps1` checks this on Windows). Remove: `schtasks /Delete /TN "Drummond PitStop helper (live)" /F`, then delete the folder.
