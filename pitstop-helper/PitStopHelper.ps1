# PitStop helper for Drummond One.
# Runs on the PitStop Server machine (switch03). It only makes outbound HTTPS calls to the portal, so no port,
# share or firewall change is needed. It asks the portal for the next file, runs PitStop Server's command-line tool
# (PitStopServerCLI.exe) on it, and posts back the JSON report, the fixed PDF (fix jobs) and page previews.
#
# Portal side (to build in wavelength-dashboard):
#   GET  {portal}/api/pitstop/next            -> 204 when nothing waits, else JSON
#        { "id": "...", "name": "flyer.pdf", "mode": "check" | "fix" | "tool", "tool": "printready", "file": "https://.../download" }
#        A tool job (client file tools, F-1494 and F-1499) runs the action lists under config "tools" for that tool name.
#   GET  {file}                                -> the file bytes (same bearer secret)
#   POST {portal}/api/pitstop/result?id=...    multipart: status (ok|error), message, report (report.json),
#                                              fixed (fixed.pdf, fix and tool jobs), preview1..previewN (PNG, first pages),
#                                              pages (one letter a page: c color, k black only, w empty; F-1498),
#                                              reportpdf (PitStop's PDF report, F-2303), picture1..12 (JPEG proof
#                                              pictures of a "jpeg" tool job, F-2304)
#   Every call sends Authorization: Bearer <secret>. The report is PitStop's JSON report, which the portal already
#   reads with summariseReport() in src/switch.js.
#
# Run:  powershell -ExecutionPolicy Bypass -File PitStopHelper.ps1 [-Once] [-ConfigPath <path>]
# Update: powershell -ExecutionPolicy Bypass -File C:\ProgramData\DrummondPitStopHelper\PitStopHelper.ps1 -SelfUpdate
#   fetches this script from the portal (GET /api/pitstop/helper-script, same secret), keeps the old copy as
#   PitStopHelper.ps1.before-update and restarts the task. Undo: copy that file back and restart the task.
# Auto-update (F-1561, D635): the portal names the SHA-256 of the script it serves on every empty poll
#   (X-Helper-Script). When it differs from this file, the helper fetches the script and runs it only when it carries
#   a signature from the release key below, made by GitHub when the script reached master (.github/workflows/
#   sign-helper.yml). The portal never holds that key, so the portal alone can't change what runs here. A signed copy
#   older than this one is refused (no rollback). It keeps .before-update, as -SelfUpdate does. Config "autoUpdate":
#   false turns it off; it is off while $releaseKey below is empty.
# Config: C:\ProgramData\DrummondPitStopHelper\config.json (written by Install-PitStopHelper.ps1).
# InDesign: with -InDesign the script runs as the InDesign exporter (D320 c, F-1504) in a signed-in session (desktop
#   InDesign can't run as SYSTEM). It never reads config.json or the secret and never calls the portal: the PitStop
#   helper (SYSTEM) takes the "indd" jobs (GET next?only=indd, only while the exporter is alive) and hands each to it
#   through C:\ProgramData\DrummondInDesignExport (in\<id>, out\<id>). The exporter opens the InDesign file from the
#   package with desktop InDesign and exports PDF/X-4 (config "indesignPreset", default [PDF/X-4:2008]); the PitStop
#   helper then checks the PDF like any other. The exporter's user may write only in that folder, never in the helper's.
# Live (D631 a): in an elevated PowerShell, PitStopHelper.ps1 -InstallLive copies this script and config.json to
#   C:\ProgramData\DrummondPitStopHelperLive with portalUrl https://app.drummond.com, asks for the live portal secret
#   (typed, not shown), and adds the task "Drummond PitStop helper (live)" (SYSTEM, at startup, restarts on failure).
#   The live copy has its own secret, work folder and log, and shares the D1-Library. InDesign jobs stay with the test
#   helper (one exporter, one hand-off folder). -SelfUpdate on the test copy updates the live copy too.

param(
  [string]$ConfigPath = "$env:ProgramData\DrummondPitStopHelper\config.json",
  [switch]$Once,
  [switch]$SelfUpdate,
  [switch]$InDesign,
  # D631 a: -InstallLive sets up a second helper beside this one for the live site (see below).
  [switch]$InstallLive,
  [switch]$TypeLiveSecret,
  [string]$LivePortalUrl = 'https://app.drummond.com'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# The hand-off folder between the PitStop helper (SYSTEM) and the InDesign exporter (the signed-in user).
$handoff = Join-Path $env:ProgramData 'DrummondInDesignExport'
if ($InDesign) {
  # The exporter can't read the helper's folder (SYSTEM and Administrators only, and its task isn't elevated), so it
  # takes its settings from settings.json, which the PitStop helper writes into the hand-off folder.
  $cfg = Get-Content -Raw (Join-Path $handoff 'settings.json') | ConvertFrom-Json
  $root = $handoff
  $work = Join-Path $handoff 'work'
  $log = Join-Path $work 'indesign.log'
} else {
  $cfg = Get-Content -Raw $ConfigPath | ConvertFrom-Json
  $root = Split-Path $ConfigPath
  $work = Join-Path $root 'work'
  $log = Join-Path $root 'helper.log'
}
$liveDir = Join-Path $env:ProgramData 'DrummondPitStopHelperLive'
$liveTask = 'Drummond PitStop helper (live)'

# F-1561 (D635): the public half of the release key that signs this script (RSA 3072, as .NET XML; made 2026-12-20,
# SHA-256 of its DER 6492104c2b4c4f2bf20bf25e120e1d9c14d6a02166ce82e8f439818bd01906bd). Empty = no auto-update.
$releaseKey = '<RSAKeyValue><Modulus>jT8YkrloKk0OPGYlHsSVfUwmFLIVbi6Hi+lpIkMLAIy53raCQKAtwHiw4nGAWBD/ez9uqrY10uoUFChNjYI0Ht1TntEalx2blxMOIBoPhQCKt7k5DYym29iFA6/sI1sq774TZY3pPpaT6Ca6TiUTRo9gNoO6J4WOx/PbvSXRBdaCyPRNwzIO+wM1Lkxn46uBHnU3/5f1atDEy8LeWZ442vMns9apYLXQQtcHezhH7DcXaSJTRWcjI6nvYlDyeWj7wBtwkKArFezXCoNV0VIeRbfY8uifS4WH9m0brbRZguQIxPG1n3yR/TelZezaBlEOAvZ38D+ocqxzG9KsMmte9I8Y0fF8xK42qtVMuSVWVnvXP83zCKkma7MJvIY656JtE7CnO7fCpWbaCP6FcnlnqRVA8Lu23+io+SYQnnKbARNzxxG9Lzmb4CCRL7AQB8yWfVhT7wjBaqbTaI7zK9jruzSQKfysDgGieGNuKmBkAQOl5NaZ6Vv6scYt40HXRQhh</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
# The signed message: "drummond-pitstop-helper|<sha256 hex of the script>|<unix seconds the script reached master>".
function Test-ReleaseSignature([string]$sha, [string]$signedAt, [string]$signature) {
  if (-not $releaseKey -or $sha -notmatch '^[0-9a-f]{64}$' -or $signedAt -notmatch '^[0-9]{9,11}$' -or -not $signature) { return $false }
  $sig = try { [Convert]::FromBase64String($signature) } catch { return $false }
  $rsa = New-Object Security.Cryptography.RSACryptoServiceProvider
  try {
    $rsa.FromXmlString($releaseKey)
    $msg = [Text.Encoding]::ASCII.GetBytes("drummond-pitstop-helper|$sha|$signedAt")
    return $rsa.VerifyData($msg, [Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'), $sig)
  } catch { return $false } finally { $rsa.Dispose() }
}
function Get-Sha256Hex([byte[]]$bytes) { -join ([Security.Cryptography.SHA256]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) }
# The signing time of the copy that runs now, kept beside it (written only after a signature checked out).
function Get-SignedAt([string]$scriptPath) {
  $f = "$scriptPath.signed-at"
  if (Test-Path -LiteralPath $f) { $v = (Get-Content -Raw -LiteralPath $f).Trim(); if ($v -match '^[0-9]{9,11}$') { return [long]$v } }
  0
}
# GET helper-script with its signature headers. Returns @{ Bytes; Text; Sha; SignedAt; Signature }.
function Get-PortalScript($http, [string]$from) {
  $resp = $http.GetAsync("$from/api/pitstop/helper-script").GetAwaiter().GetResult()
  if ([int]$resp.StatusCode -ne 200) { throw "$from answered $([int]$resp.StatusCode) for the helper script." }
  $bytes = $resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
  $text = (New-Object Text.UTF8Encoding $false, $true).GetString($bytes)
  if ($text.Length -lt 2000 -or $text -notmatch '# PitStop helper for Drummond One') { throw "$from did not send the helper script." }
  $errs = $null
  [void][Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$errs)
  if ($errs -and $errs.Count) { throw "The script from $from has $($errs.Count) syntax errors (first: $($errs[0].Message)); nothing was changed." }
  $h = { param($n) $v = $null; if ($resp.Headers.TryGetValues($n, [ref]$v)) { [string]@($v)[0] } else { '' } }
  @{ Bytes = $bytes; Text = $text; Sha = (Get-Sha256Hex $bytes); SignedAt = (& $h 'X-Helper-Signed-At'); Signature = (& $h 'X-Helper-Signature') }
}
# The live helper's folder holds its secret and the script its SYSTEM task runs, so it is trusted only when it is a
# real folder (not a link), owned by SYSTEM or Administrators, with a protected list naming no one else. A folder that
# isn't (someone made it first) is moved aside and a new one made with its permissions in the same call.
function Test-LiveFolder([string]$p) {
  if (-not (Test-Path -LiteralPath $p -PathType Container)) { return $false }
  if ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { return $false }
  $a = Get-Acl -LiteralPath $p
  if (-not $a.AreAccessRulesProtected) { return $false }
  if ($a.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-18', 'S-1-5-32-544') { return $false }
  foreach ($r in $a.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
    if ($r.IdentityReference.Value -notin 'S-1-5-18', 'S-1-5-32-544') { return $false }
  }
  return $true
}
function New-LiveFolder([string]$p) {
  if (Test-Path -LiteralPath $p) {
    if (Test-LiveFolder $p) { return }
    $aside = "$p.untrusted-$((Get-Date).ToString('yyyyMMddHHmmss'))"
    [IO.Directory]::Move($p, $aside)
    "The live folder was not as set up; moved aside to $aside"
  }
  $s = New-Object Security.AccessControl.DirectorySecurity
  $s.SetAccessRuleProtection($true, $false)
  $s.SetOwner((New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'))
  $inh = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
  $none = [Security.AccessControl.PropagationFlags]::None
  $full = [Security.AccessControl.FileSystemRights]::FullControl
  $allow = [Security.AccessControl.AccessControlType]::Allow
  foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
    $id = New-Object Security.Principal.SecurityIdentifier $sid
    $s.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $id, $full, $inh, $none, $allow))
  }
  [void][IO.Directory]::CreateDirectory($p, $s)
  if (-not (Test-LiveFolder $p)) { throw "The live folder $p is not ours; nothing was installed." }
}
if ($InstallLive) {
  if ($InDesign -or $root -eq $liveDir) { throw 'Run -InstallLive from the test helper''s copy.' }
  New-LiveFolder $liveDir
  Copy-Item -Force $PSCommandPath (Join-Path $liveDir 'PitStopHelper.ps1')
  $live = Get-Content -Raw $ConfigPath | ConvertFrom-Json
  $live.portalUrl = $LivePortalUrl.TrimEnd('/')
  if (-not $live.library) { $live | Add-Member -NotePropertyName library -NotePropertyValue (Join-Path $root 'D1-Library') }
  $live.PSObject.Properties.Remove('indesignUser')
  $live | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 (Join-Path $liveDir 'config.json')
  # The live key is made here and paired with the live site (POST /api/pitstop/enroll): the site keeps only its hash and
  # answers with a pairing code, shown below, which Chris approves. Nothing is copied or typed. -TypeLiveSecret asks for
  # the live Worker's PITSTOP_HELPER_SECRET instead.
  Add-Type -AssemblyName System.Security
  if ($TypeLiveSecret) {
    $ss = Read-Host -AsSecureString 'Live portal secret for the PitStop helper'
    $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss))
  } else {
    $rb = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($rb)
    $plain = -join ($rb | ForEach-Object { $_.ToString('x2') })
    $hc = New-Object System.Net.Http.HttpClient
    $body = New-Object System.Net.Http.StringContent((@{ key = $plain } | ConvertTo-Json -Compress), [Text.Encoding]::UTF8, 'application/json')
    $er = $hc.PostAsync("$($live.portalUrl)/api/pitstop/enroll", $body).Result
    if (-not $er.IsSuccessStatusCode) { throw "The live site would not pair ($([int]$er.StatusCode)): $($er.Content.ReadAsStringAsync().Result)" }
    $code = ($er.Content.ReadAsStringAsync().Result | ConvertFrom-Json).code
    ''
    "Pairing code: $code"
    'Waiting for approval (up to 30 minutes)...'
    $hc.DefaultRequestHeaders.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $plain)
    $until = (Get-Date).AddMinutes(30)
    $ok = $false
    while ((Get-Date) -lt $until) {
      Start-Sleep 10
      $pr = $hc.GetAsync("$($live.portalUrl)/api/pitstop/helper-script").Result
      if ($pr.IsSuccessStatusCode) { $ok = $true; break }
    }
    if (-not $ok) { throw "Pairing code $code was not approved in 30 minutes; nothing was saved. Run -InstallLive again." }
    'Approved.'
  }
  if ($plain.Length -lt 32) { throw 'That secret is too short.' }
  $enc = [Security.Cryptography.ProtectedData]::Protect([Text.Encoding]::UTF8.GetBytes($plain), $null, 'LocalMachine')
  [IO.File]::WriteAllBytes((Join-Path $liveDir 'secret.bin'), $enc)
  $plain = $null
  if (-not (Test-LiveFolder $liveDir)) { throw "The live folder $liveDir changed during setup; the task was not added." }
  $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$liveDir\PitStopHelper.ps1`" -ConfigPath `"$liveDir\config.json`""
  $trigger = New-ScheduledTaskTrigger -AtStartup
  $settings = New-ScheduledTaskSettingsSet -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable
  # A copy already running still holds the old secret (read once at start), and Start-ScheduledTask does nothing to a
  # running task: stop it first so the new secret.bin is read.
  Stop-ScheduledTask -TaskName $liveTask -ErrorAction SilentlyContinue
  foreach ($w in 1..15) { $st = Get-ScheduledTask -TaskName $liveTask -ErrorAction SilentlyContinue; if (-not $st -or $st.State -ne 'Running') { break }; Start-Sleep 1 }
  Register-ScheduledTask -TaskName $liveTask -Action $action -Trigger $trigger -Settings $settings -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
  Start-ScheduledTask -TaskName $liveTask
  Start-Sleep 8
  "Live helper installed. Task state: $((Get-ScheduledTask -TaskName $liveTask).State). Log: $liveDir\helper.log"
  Get-Content (Join-Path $liveDir 'helper.log') -ErrorAction SilentlyContinue | Select-Object -Last 5
  return
}
$inddProgId = if ($cfg.indesignProgId) { $cfg.indesignProgId } else { 'InDesign.Application' }
New-Item -ItemType Directory -Force -Path $work | Out-Null

# Council 12-13: every PitStop CLI and Ghostscript run has a time limit (config "runMinutes", default 20). A run that
# hangs on a bad file is ended with its child processes, and the job gets an error instead of holding the helper.
$script:runMinutes = if ($cfg.runMinutes) { [int]$cfg.runMinutes } else { 20 }
function Invoke-Native([string]$exe, [string[]]$argList, [string]$stderr, [string]$stdout = $null) {
  $sp = @{ FilePath = $exe; ArgumentList = $argList; PassThru = $true; NoNewWindow = $true; RedirectStandardError = $stderr }
  if ($stdout) { $sp.RedirectStandardOutput = $stdout }
  $p = Start-Process @sp
  $null = $p.Handle   # keeps ExitCode readable after the process ends
  if (-not $p.WaitForExit($script:runMinutes * 60000)) {
    & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null
    Write-Log "$(Split-Path $exe -Leaf) ran over $($script:runMinutes) minutes and was stopped"
    return -999
  }
  $p.WaitForExit()
  return $p.ExitCode
}

function Write-Log($msg) {
  $line = "{0:u} {1}" -f (Get-Date).ToUniversalTime(), $msg
  Add-Content -Path $log -Value $line
  if ((Get-Item $log).Length -gt 5MB) { Move-Item -Force $log "$log.1" }
}

# The secret is stored encrypted with machine-scope DPAPI in secret.bin, readable only by SYSTEM and Administrators.
function Get-Secret {
  Add-Type -AssemblyName System.Security
  $enc = [IO.File]::ReadAllBytes((Join-Path $root 'secret.bin'))
  [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect($enc, $null, 'LocalMachine'))
}

function New-PortalClient([string]$name, [string]$tools) {
  $c = New-Object System.Net.Http.HttpClient
  $c.Timeout = [TimeSpan]::FromMinutes(10)
  $c.DefaultRequestHeaders.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', (Get-Secret))
  $c.DefaultRequestHeaders.UserAgent.ParseAdd("DrummondPitStopHelper/2 ($((Get-FileHash -Algorithm SHA256 -LiteralPath $PSCommandPath).Hash.Substring(0, 8).ToLower()))")   # which copy runs, seen in pitstop_helper_state
  $c.DefaultRequestHeaders.Add('X-Helper-Name', $name)
  if ($tools) { $c.DefaultRequestHeaders.Add('X-Helper-Tools', $tools) }
  $c
}
if (-not $InDesign) {
  # The PitStop tools set up here (config "tools"), named on every poll so the portal offers only those (F-1494, F-1499).
  $toolNames = @(if ($cfg.tools) { $cfg.tools.PSObject.Properties | ForEach-Object { $_.Name } })
  # F-1505: EPS and PostScript to PDF with Ghostscript (config "ghostscript", the path to gswin64c.exe), as tool "topdf".
  # F-2157: separations and ink coverage, also with Ghostscript, as tool "seps". F-5450: type turned to outlines, as tool
  # "outline". F-5451: a small screen-color copy to share, as tool "small".
  if ($cfg.ghostscript -and (Test-Path $cfg.ghostscript)) { $toolNames += 'topdf'; $toolNames += 'seps'; $toolNames += 'outline'; $toolNames += 'small' }
  # F-2301: flattening needs only the CLI itself, so it is always offered (config "noFlatten": true turns it off).
  if (-not $cfg.noFlatten) { $toolNames += 'flatten' }
  # F-2304: proof pictures (JPEG, trimmed, RGB) and F-2306: TIFF to PDF need only the CLI too (config "noJpeg",
  # "noTiff" turn them off).
  if (-not $cfg.noJpeg) { $toolNames += 'jpeg' }
  if (-not $cfg.noTiff) { $toolNames += 'tiff' }
  # F-2305: a check against the Ghent Workgroup print standard, offered only when its preflight profile is found:
  # config "gwgProfile" (a full path), else the newest GWG sheetfed CMYK profile in PitStop Server's own library.
  $profilesRoot = if ($cfg.stockProfiles) { $cfg.stockProfiles } else { 'C:\Program Files\Enfocus\Enfocus PitStop Server 26\Resources\PDF Profiles' }
  $gwgProfile = if ($cfg.gwgProfile -and (Test-Path $cfg.gwgProfile)) { $cfg.gwgProfile } else {
    $all = @(if (Test-Path $profilesRoot) { Get-ChildItem -Path $profilesRoot -Recurse -File -Filter '*.ppp' -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -match 'GWG' } })
    $pick = @($all | Where-Object { $_.BaseName -match 'Sheet' -and $_.BaseName -match 'CMYK' -and $_.BaseName -notmatch 'Spot|RGB' } | Sort-Object BaseName -Descending) + @($all | Sort-Object BaseName -Descending)
    if ($pick.Count) { $pick[0].FullName } else { $null }
  }
  if ($gwgProfile) { $toolNames += 'gwg' }
  # F-2309 (D792 a): "Our press CMYK". PitStop's Convert color step has no profile of its own: the CMYK it makes comes
  # from the run's color management. So the tool runs stock lists (RGB to CMYK, then looks-black to black) with the
  # house profile, GRACoL 2013 CRPC6, as the CMYK target. Config "houseCmykProfile" names another .icc; config
  # tools.housecmyk names other lists; "noHouseCmyk" turns it off. Offered only when the profile and lists are found.
  $resRoot = Split-Path $profilesRoot
  $houseIcc = if ($cfg.houseCmykProfile) { [string]$cfg.houseCmykProfile } else { Join-Path $resRoot 'ICC\IDEAlliance\GRACoL2013_CRPC6.icc' }
  $houseLists = @(if ($cfg.tools -and $cfg.tools.housecmyk) { $cfg.tools.housecmyk } else {
    $colorLists = Join-Path $resRoot 'Action Lists\Color'
    foreach ($n in @('Convert all RGB to CMYK', 'If it looks Black and convert to Black')) {
      $f = Join-Path $colorLists "$n.eal"
      if (Test-Path $f) { $f }
    }
  })
  $srgb = Join-Path $env:SystemRoot 'System32\spool\drivers\color\sRGB Color Space Profile.icm'
  if (-not $cfg.noHouseCmyk -and (Test-Path $houseIcc) -and $houseLists.Count -and $toolNames -notcontains 'housecmyk') { $toolNames += 'housecmyk' }
  $client = New-PortalClient 'pitstop' ($toolNames -join ',')
  # InDesign jobs are asked for on their own lane, named "indesign" with tool "indd", only while the exporter is alive.
  $inddClient = if ([type]::GetTypeFromProgID($inddProgId)) { New-PortalClient 'indesign' 'indd' } else { $null }
  $portal = $cfg.portalUrl.TrimEnd('/')
}

if ($SelfUpdate) {
  # Council 12-13: a script is written only when it parses with no errors, and each copy takes its script from its OWN
  # portal with its own secret: the test copy from the test site, the live copy from the live site. So a broken or
  # unfinished script on the test site can never reach the live helper.
  # Writes a fetched script in place, keeping .before-update. Its signing time is kept only when its signature checks
  # out (F-1561), so auto-update later refuses anything signed before it; otherwise the old record is removed.
  function Write-Script([string]$path, $got) {
    if (Test-Path -LiteralPath $path) { Copy-Item -Force -LiteralPath $path "$path.before-update" }
    [IO.File]::WriteAllBytes($path, $got.Bytes)
    if (Test-ReleaseSignature $got.Sha $got.SignedAt $got.Signature) { Set-Content -LiteralPath "$path.signed-at" -Value $got.SignedAt -Encoding ASCII }
    else { Remove-Item -LiteralPath "$path.signed-at" -Force -ErrorAction SilentlyContinue }
  }
  $got = Get-PortalScript $client $portal
  $me = $PSCommandPath
  Write-Script $me $got
  Write-Log "helper updated from $portal ($($got.Text.Length) characters)"
  # D631 a: the live copy, from the live site.
  $liveCopy = Join-Path $liveDir 'PitStopHelper.ps1'
  if ($root -ne $liveDir -and (Test-Path -LiteralPath $liveDir)) {
    if (-not (Test-LiveFolder $liveDir)) {
      Write-Log "live helper folder is not as set up; live copy not updated"
      "The live folder $liveDir is not as set up, so the live copy was not updated. Run -InstallLive again."
    } else {
      try {
        $liveCfg = Get-Content -Raw (Join-Path $liveDir 'config.json') | ConvertFrom-Json
        $livePortal = ([string]$liveCfg.portalUrl).TrimEnd('/')
        if ($livePortal -notmatch '^https://') { throw 'the live config has no https portal' }
        Add-Type -AssemblyName System.Security
        $liveKey = [Text.Encoding]::UTF8.GetString([Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes((Join-Path $liveDir 'secret.bin')), $null, 'LocalMachine'))
        $liveHttp = New-Object System.Net.Http.HttpClient
        $liveHttp.Timeout = [TimeSpan]::FromMinutes(2)
        $liveHttp.DefaultRequestHeaders.Authorization = New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $liveKey)
        $liveKey = $null
        $liveGot = Get-PortalScript $liveHttp $livePortal
        Write-Script $liveCopy $liveGot
        Write-Log "live helper updated from $livePortal ($($liveGot.Text.Length) characters)"
      } catch {
        Write-Log "live copy not updated: $($_.Exception.Message)"
        "The live copy was not updated: $($_.Exception.Message)"
      }
    }
  }
  # Stop each task, wait for it to stop, then start it, so the new script is read. One failing doesn't stop the rest.
  foreach ($t in 'Drummond PitStop helper', $liveTask, 'Drummond InDesign export') {
    try {
      if (-not (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue)) { continue }
      Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
      foreach ($w in 1..15) { if ((Get-ScheduledTask -TaskName $t).State -ne 'Running') { break }; Start-Sleep 1 }
      if ((Get-ScheduledTask -TaskName $t).State -ne 'Disabled') { Start-ScheduledTask -TaskName $t }
    } catch { Write-Log "restart of $t failed: $($_.Exception.Message)" }
  }
  "Updated. The old copy is $me.before-update"
  return
}

function Esc([string]$s) { [Security.SecurityElement]::Escape($s) }

# Keeps the InDesign exporter task's hand-off folder set up (Sync-Handoff), writes the exporter's settings and a copy
# of this script there, and points the task at that copy. The portal secret never goes there. The exporter's account
# comes only from config.json ("indesignUser", which only SYSTEM and Administrators can write): a task that runs as
# anyone else gets no hand-off, and InDesign jobs aren't taken.
$script:exporterOk = $false
function Get-IndesignSid {
  if (-not $cfg.indesignUser) { return $null }
  (New-Object Security.Principal.NTAccount ([string]$cfg.indesignUser)).Translate([Security.Principal.SecurityIdentifier])
}
function Sync-Exporter {
  $script:exporterOk = $false
  $t = Get-ScheduledTask -TaskName 'Drummond InDesign export' -ErrorAction SilentlyContinue
  if (-not $t) { return }
  $want = Get-IndesignSid
  if (-not $want) { if (-not $script:warnedUser) { Write-Log 'InDesign exporter off: config has no "indesignUser"'; $script:warnedUser = $true }; return }
  $user = [string]$t.Principal.UserId
  $got = try { (New-Object Security.Principal.NTAccount $user).Translate([Security.Principal.SecurityIdentifier]) } catch { $null }
  if (-not $got -or $got.Value -ne $want.Value) {
    if ($script:warnedUser -ne $user) { Write-Log "InDesign exporter off: the task runs as $user, not the configured exporter account"; $script:warnedUser = $user }
    return
  }
  if (-not (Sync-Handoff $want)) { return }
  $set = [ordered]@{ indesignProgId = $cfg.indesignProgId; indesignPreset = $cfg.indesignPreset } | ConvertTo-Json -Compress
  $setPath = Join-Path $handoff 'settings.json'
  if (-not (Test-Path $setPath) -or (Get-Content -Raw $setPath).Trim() -ne $set) { Set-Content -Encoding UTF8 -Path $setPath -Value $set }
  $copy = Join-Path $handoff 'PitStopHelper.ps1'
  $restart = $false
  if (-not (Test-Path $copy) -or (Get-FileHash $copy -Algorithm SHA256).Hash -ne (Get-FileHash $PSCommandPath -Algorithm SHA256).Hash) {
    Copy-Item -Force $PSCommandPath $copy
    Write-Log 'InDesign exporter script copied to the hand-off folder'
    $restart = $true
  }
  $a = @($t.Actions)[0]
  if ($a -and [string]$a.Arguments -notlike "*$copy*") {
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$copy`" -InDesign"
    Set-ScheduledTask -TaskName 'Drummond InDesign export' -Action $act | Out-Null
    Write-Log 'InDesign exporter task now runs the hand-off copy'
    $restart = $true
  }
  if ($restart -and $t.State -ne 'Disabled') { Stop-ScheduledTask -TaskName 'Drummond InDesign export' -ErrorAction SilentlyContinue; Start-ScheduledTask -TaskName 'Drummond InDesign export' -ErrorAction SilentlyContinue }
  $script:exporterOk = $true
}

# The hand-off folder's permissions, each a fresh, protected list (nothing inherited from ProgramData), owned by SYSTEM:
#   root, stage, in and each job in in\<id>: SYSTEM and Administrators full, the exporter's user read only
#   out, work ("box"): the same, plus the user may add items to the folder and change what it adds, but can't
#     delete or replace the folder itself; each box holds a .keep file the user can only read, so none can be emptied
#     and turned into a junction
$sidSystem = New-Object Security.Principal.SecurityIdentifier 'S-1-5-18'
$sidAdmins = New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544'
function New-HandoffAcl([Security.Principal.SecurityIdentifier]$u, [string]$kind) {
  $R = [Security.AccessControl.FileSystemRights]
  $none = [Security.AccessControl.PropagationFlags]::None
  $allow = [Security.AccessControl.AccessControlType]::Allow
  # Enum values go in variables: as a bare New-Object argument, [Type]::Value is read as text and fails.
  $inhNone = [Security.AccessControl.InheritanceFlags]::None
  $inheritOnly = [Security.AccessControl.PropagationFlags]::InheritOnly
  if ($kind -eq 'keep') { $s = New-Object Security.AccessControl.FileSecurity; $inh = [Security.AccessControl.InheritanceFlags]::None }
  else { $s = New-Object Security.AccessControl.DirectorySecurity; $inh = [Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit' }
  $s.SetAccessRuleProtection($true, $false)
  $s.SetOwner($sidSystem)
  foreach ($id in $sidSystem, $sidAdmins) { $s.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $id, $R::FullControl, $inh, $none, $allow)) }
  if ($kind -eq 'keep') { $s.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $u, $R::Read, $inh, $none, $allow)) }
  elseif ($kind -eq 'box') {
    $s.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $u, ($R::ReadAndExecute -bor $R::CreateFiles -bor $R::CreateDirectories), $inhNone, $none, $allow))
    $s.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $u, $R::Modify, $inh, $inheritOnly, $allow))
  } else { $s.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule $u, $R::ReadAndExecute, $inh, $none, $allow)) }
  $s
}
# True when $p is a plain file or folder that SYSTEM or Administrators own, with a protected list naming no one but
# SYSTEM, Administrators and the exporter's user.
function Test-HandoffAcl([string]$p, [Security.Principal.SecurityIdentifier]$u) {
  if (-not (Test-Path -LiteralPath $p) -or -not (Test-Plain $p)) { return $false }
  $a = Get-Acl -LiteralPath $p
  if (-not $a.AreAccessRulesProtected) { return $false }
  if ($a.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $sidSystem.Value, $sidAdmins.Value) { return $false }
  foreach ($r in $a.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])) {
    if ($r.IdentityReference.Value -notin $sidSystem.Value, $sidAdmins.Value, $u.Value) { return $false }
  }
  return $true
}
# Checked on every poll. A hand-off folder that isn't exactly as set up here (someone else made it first, a list was
# changed, a .keep is gone) is moved aside and never used, and a new one is made next time. A new folder is made with
# its permissions in the same call, so no one can get in between.
function Sync-Handoff([Security.Principal.SecurityIdentifier]$u) {
  $boxes = 'out', 'work'
  if (Test-Path -LiteralPath $handoff) {
    $ok = Test-HandoffAcl $handoff $u
    foreach ($n in @($boxes) + 'stage', 'in') { $ok = $ok -and (Test-HandoffAcl (Join-Path $handoff $n) $u) }
    foreach ($n in $boxes) { $ok = $ok -and (Test-HandoffAcl (Join-Path $handoff "$n\.keep") $u) }
    if ($ok) { return $true }
    $aside = "$handoff.untrusted-$((Get-Date).ToString('yyyyMMddHHmmss'))"
    [IO.Directory]::Move($handoff, $aside)
    Write-Log "InDesign hand-off folder was not as set up; moved aside to $aside"
    return $false
  }
  [void][IO.Directory]::CreateDirectory($handoff, (New-HandoffAcl $u 'root'))
  if (-not (Test-HandoffAcl $handoff $u)) { throw 'the new hand-off folder is not ours' }
  foreach ($n in 'stage', 'in') { [void][IO.Directory]::CreateDirectory((Join-Path $handoff $n), (New-HandoffAcl $u 'root')) }
  foreach ($n in $boxes) {
    $d = Join-Path $handoff $n
    # Made read-only for the user first, given its .keep, and only then opened for adding.
    [void][IO.Directory]::CreateDirectory($d, (New-HandoffAcl $u 'root'))
    $keep = Join-Path $d '.keep'
    [IO.File]::WriteAllText($keep, 'Keeps this folder from being emptied (F-1571).')
    Set-Acl -LiteralPath $keep -AclObject (New-HandoffAcl $u 'keep')
    Set-Acl -LiteralPath $d -AclObject (New-HandoffAcl $u 'box')
  }
  Write-Log "InDesign hand-off folder ready for $($cfg.indesignUser)"
  return $true
}

# True while the exporter is running: it touches work\alive.txt every few seconds.
function Test-ExporterAlive {
  $f = Join-Path $handoff 'work\alive.txt'
  (Test-Path $f) -and ((Get-Date) - (Get-Item $f).LastWriteTime).TotalMinutes -lt 3
}

# Brings the exporter back when it goes quiet (2026-12-22: it stopped for hours with nothing in its log, and the
# task's own restart setting didn't start it again). A task that isn't running is started after 5 quiet minutes. One
# that still says Running may be on a long export, which doesn't touch alive.txt, so it gets 20 minutes, and the
# main loop doesn't ask while a job is with it. Quiet time counts from when this helper first saw it, so a restart of the server
# or the helper never counts as quiet. Tries are spaced 10, 20, 40, then 60 minutes apart (nobody signed in = it can't
# start). A Disabled task was turned off by a person and is left alone, and InDesign itself is never closed.
$script:exporterQuiet = $null
$script:exporterTries = 0
$script:exporterNextTry = [datetime]::MinValue
function Restore-Exporter {
  $now = Get-Date
  if (Test-ExporterAlive) {
    if ($script:exporterTries) { Write-Log 'InDesign exporter is answering again' }
    $script:exporterQuiet = $null; $script:exporterTries = 0; $script:exporterNextTry = [datetime]::MinValue
    return
  }
  if (-not $script:exporterQuiet) { $script:exporterQuiet = $now }
  if ($now -lt $script:exporterNextTry) { return }
  $name = 'Drummond InDesign export'
  $state = [string](Get-ScheduledTask -TaskName $name -ErrorAction Stop).State
  if ($state -eq 'Disabled') { return }
  $quiet = ($now - $script:exporterQuiet).TotalMinutes
  if ($quiet -lt $(if ($state -eq 'Running') { 20 } else { 5 })) { return }
  $script:exporterTries++
  $script:exporterNextTry = $now.AddMinutes([Math]::Min(60, 10 * [Math]::Pow(2, [Math]::Min(3, $script:exporterTries - 1))))
  $last = (Get-ScheduledTaskInfo -TaskName $name -ErrorAction SilentlyContinue).LastTaskResult
  Write-Log "InDesign exporter quiet for $([int]$quiet) minutes (task $state, last result $last); restarting it, try $($script:exporterTries)"
  if ($state -eq 'Running') {
    Stop-ScheduledTask -TaskName $name
    foreach ($w in 1..15) { if ([string](Get-ScheduledTask -TaskName $name).State -ne 'Running') { break }; Start-Sleep 1 }
  }
  Start-ScheduledTask -TaskName $name
  $script:exporterQuiet = $now   # a new start gets its full time before it counts as quiet again
}

# Reads a file the exporter's user wrote, opening it once: never through a junction, symlink or hard link. The open
# doesn't follow a link at the end, and the handle's final path must be the path asked for (so no folder on the way
# was a link), with one name only (no hard link) and no reparse point. The bytes come from that same handle.
if (-not $InDesign) {
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
public static class DrummondHandoff {
  [StructLayout(LayoutKind.Sequential)]
  struct BHFI { public uint attrs, ctLo, ctHi, atLo, atHi, wtLo, wtHi, vol, sizeHi, sizeLo, links, idxHi, idxLo; }   // FILETIME as two uints: native layout, links at offset 40
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool GetFileInformationByHandle(SafeFileHandle h, out BHFI info);
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
  static extern uint GetFinalPathNameByHandleW(SafeFileHandle h, StringBuilder buf, uint len, uint flags);
  public static byte[] ReadNoLink(string path, long max) {
    string want = Path.GetFullPath(path);
    // GENERIC_READ, share read, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT
    SafeFileHandle h = CreateFileW(want, 0x80000000, 1, IntPtr.Zero, 3, 0x00200000, IntPtr.Zero);
    if (h.IsInvalid) throw new IOException("can't open " + want + " (" + Marshal.GetLastWin32Error() + ")");
    using (FileStream fs = new FileStream(h, FileAccess.Read)) {
      BHFI i;
      if (!GetFileInformationByHandle(h, out i)) throw new IOException("can't read the file's details");
      if ((i.attrs & 0x400) != 0) throw new IOException(want + " is a link");
      if ((i.attrs & 0x10) != 0) throw new IOException(want + " is a folder");
      if (i.links != 1) throw new IOException(want + " has more than one name");
      StringBuilder sb = new StringBuilder(1024);
      uint n = GetFinalPathNameByHandleW(h, sb, 1024, 0);
      if (n == 0 || n >= 1024) throw new IOException("can't read the file's final path");
      string got = sb.ToString();
      if (got.StartsWith(@"\\?\UNC\")) got = @"\\" + got.Substring(8);
      else if (got.StartsWith(@"\\?\")) got = got.Substring(4);
      if (!string.Equals(got, want, StringComparison.OrdinalIgnoreCase)) throw new IOException(want + " leads to " + got);
      if (fs.Length > max) throw new IOException(want + " is too large");
      byte[] b = new byte[fs.Length];
      int off = 0;
      while (off < b.Length) { int r = fs.Read(b, off, b.Length - off); if (r <= 0) break; off += r; }
      if (off != b.Length) throw new IOException(want + " changed while being read");
      return b;
    }
  }
}
'@
}

# The exporter's user can write in out and work, so SYSTEM never follows a link it may have planted there: a path
# that is a junction or symlink is refused, and folders are removed with rd, which removes a junction without entering.
function Test-Plain([string]$p) {
  $i = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
  (-not $i) -or -not ($i.Attributes -band [IO.FileAttributes]::ReparsePoint)
}
# Every part of $p from the hand-off folder down must be a plain folder or file, checked just before each use.
function Test-PlainPath([string]$p) {
  $base = [IO.Path]::GetFullPath($handoff).TrimEnd('\')
  $full = [IO.Path]::GetFullPath($p).TrimEnd('\')
  if (-not $full.StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { return $false }
  $cur = $base
  if (-not (Test-Plain $cur)) { return $false }
  foreach ($part in ($full.Substring($base.Length) -split '\\' | Where-Object { $_ })) {
    $cur = Join-Path $cur $part
    if (-not (Test-Plain $cur)) { return $false }
  }
  return $true
}
# Only for SYSTEM's own trees (stage\<id>, in\<id>), where the user can only read. rd removes a junction itself
# without entering it, and the parents are checked first.
function Remove-HandoffDir([string]$p) {
  if (-not (Test-Path -LiteralPath $p)) { return }
  if (-not (Test-PlainPath (Split-Path $p))) { Write-Log "not removing ${p}: a link on the way"; return }
  cmd /c rd /s /q "`"$p`"" 2>$null | Out-Null
}

# The PitStop helper's side of an InDesign job, in two steps so other files are checked while InDesign works (F-5454):
# Start-Handoff puts the file in in\<id>; Receive-Handoff, asked on every pass of the main loop, takes the PDF once the
# exporter has written out\<id>\result.json, or gives up after 15 minutes. Both return '' or a sentence for the customer.
# SYSTEM never deletes or writes in out\<id>, which the exporter's user owns: the exporter removes it once in\<id> is gone.
function Start-Handoff($id, $src, $name) {
  $key = $id -replace '[^\w.-]', '_'
  $inDir = Join-Path $handoff "in\$key"
  $outDir = Join-Path $handoff "out\$key"
  $stage = Join-Path $handoff "stage\$key"
  $u = Get-IndesignSid
  # Only SYSTEM makes folders in in; one that isn't ours is never entered or removed.
  if ((Test-Path -LiteralPath $inDir) -and -not (Test-HandoffAcl $inDir $u)) { throw "in\$key is not ours" }
  Remove-HandoffDir $inDir
  # A result left from an earlier try of the same file: the exporter clears it within a few seconds.
  $wait = (Get-Date).AddMinutes(1)
  while (Test-Path -LiteralPath $outDir) {
    if ((Get-Date) -gt $wait) { return "We couldn't make the PDF from your InDesign file. Prepress will take a look." }
    Start-Sleep -Seconds 3
  }
  # The job is built in stage, where only SYSTEM and Administrators write, with its own protected permissions (the
  # user may read), then moved into in in one step. Anything already at in\<id> makes the move fail.
  Remove-HandoffDir $stage
  if (-not (Test-PlainPath (Join-Path $handoff 'stage'))) { throw 'the stage folder is a link' }
  [void][IO.Directory]::CreateDirectory($stage, (New-HandoffAcl $u 'root'))
  if (-not (Test-HandoffAcl $stage $u)) { Remove-HandoffDir $stage; throw 'the stage folder for this job is not ours' }
  Copy-Item -Force $src (Join-Path $stage 'input.src')
  @{ name = [string]$name } | ConvertTo-Json -Compress | Set-Content -Encoding UTF8 (Join-Path $stage 'job.json')
  if (-not (Test-PlainPath (Join-Path $handoff 'in'))) { Remove-HandoffDir $stage; throw 'the in folder is a link' }
  try { [IO.Directory]::Move($stage, $inDir) } catch { Remove-HandoffDir $stage; throw "could not hand the job over: $($_.Exception.Message)" }
  return ''
}
# True once the exporter has answered or its time ($until) is up.
function Test-HandoffDone($id, [datetime]$until) {
  (Test-Path -LiteralPath (Join-Path $handoff "out\$($id -replace '[^\w.-]', '_')\result.json")) -or (Get-Date) -gt $until
}
function Receive-Handoff($id, $pdfOut) {
  $key = $id -replace '[^\w.-]', '_'
  $inDir = Join-Path $handoff "in\$key"
  $outDir = Join-Path $handoff "out\$key"
  $u = Get-IndesignSid
  try {
    $res = Join-Path $outDir 'result.json'
    if (-not (Test-Path -LiteralPath $res)) { return "We couldn't make the PDF from your InDesign file in time. Prepress will take a look." }
    Start-Sleep -Milliseconds 500
    $pdf = Join-Path $outDir 'output.pdf'
    $refused = "We couldn't make the PDF from your InDesign file. Prepress will take a look."
    try { $resBytes = [DrummondHandoff]::ReadNoLink($res, 1MB) } catch { Write-Log "job $id hand-off refused: $($_.Exception.Message)"; return $refused }
    $why = [string]([Text.Encoding]::UTF8.GetString($resBytes).TrimStart([char]0xFEFF) | ConvertFrom-Json).why
    if ($why) { return $why.Substring(0, [Math]::Min(500, $why.Length)) }
    if (-not (Test-Path -LiteralPath $pdf)) { return "We couldn't make the PDF from your InDesign file." }
    try { [IO.File]::WriteAllBytes($pdfOut, [DrummondHandoff]::ReadNoLink($pdf, 2GB - 1)) } catch { Write-Log "job $id hand-off refused: $($_.Exception.Message)"; return $refused }
    return ''
  } finally { if (-not (Test-Path -LiteralPath $inDir) -or (Test-HandoffAcl $inDir $u)) { Remove-HandoffDir $inDir } }   # SYSTEM's own tree; the exporter removes out\<id>
}

# Opens a customer zip into $dest, entry by entry. Every entry must land under $dest: no absolute paths, drive
# letters, colons or '..' parts. Caps the entry count and the bytes written, counted as they are written.
# Returns '' when done, else a sentence for the customer.
function Expand-Package($zipPath, $dest) {
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  $root = [IO.Path]::GetFullPath($dest).TrimEnd('\') + '\'
  $maxEntries = 5000
  $maxBytes = 4GB
  $z = [IO.Compression.ZipFile]::OpenRead($zipPath)
  try {
    if ($z.Entries.Count -gt $maxEntries) { return 'The package has too many files to open.' }
    $total = [long]0
    $buf = New-Object byte[] 65536
    foreach ($e in $z.Entries) {
      $n = $e.FullName
      if (-not $n -or $n -match '^[\\/]' -or $n -match ':' -or $n -match '(^|[\\/])\.\.([\\/]|$)') { return 'The package has a file name we can''t open.' }
      $to = [IO.Path]::GetFullPath([IO.Path]::Combine($root, $n.Replace('/', '\')))
      if (-not $to.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { return 'The package has a file name we can''t open.' }
      if ($n.EndsWith('/') -or $n.EndsWith('\')) { New-Item -ItemType Directory -Force -Path $to | Out-Null; continue }
      New-Item -ItemType Directory -Force -Path ([IO.Path]::GetDirectoryName($to)) | Out-Null
      $in = $e.Open()
      $out = [IO.File]::Open($to, [IO.FileMode]::Create, [IO.FileAccess]::Write)
      try {
        while (($r = $in.Read($buf, 0, $buf.Length)) -gt 0) {
          $total += $r
          if ($total -gt $maxBytes) { return 'The package is too large to open.' }
          $out.Write($buf, 0, $r)
        }
      } finally { $out.Dispose(); $in.Dispose() }
    }
  } finally { $z.Dispose() }
  return ''
}

# True when an InDesign link points at a file inside $root. UNC paths and URLs never count.
function Test-InPackage([string]$path, [string]$root) {
  if (-not $path -or $path.StartsWith('\\') -or $path.StartsWith('//') -or $path -match '^[A-Za-z][A-Za-z0-9+.-]+://') { return $false }
  try { $full = [IO.Path]::GetFullPath($path) } catch { return $false }
  $r = [IO.Path]::GetFullPath($root).TrimEnd('\') + '\'
  return $full.StartsWith($r, [StringComparison]::OrdinalIgnoreCase)
}

# Before InDesign opens a document: the link paths in its XMP manifest. False when any is a network path (UNC, or a
# file: URL with a host) or a non-file URL, so InDesign never reaches out for it while opening.
function Test-InddLinksLocal([string]$path) {
  $text = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($path))
  $vals = [regex]::Matches($text, '<stRef:(?:filePath|lastURL)>([^<]{1,4096})</stRef:|stRef:(?:filePath|lastURL)="([^"]{1,4096})"')
  foreach ($m in $vals) {
    $v = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[2].Value }
    try { $v = [Uri]::UnescapeDataString($v.Trim()) } catch { }
    if ($v.StartsWith('\\') -or $v.StartsWith('//') -or $v -match '^file://[^/]' -or ($v -match '^[A-Za-z][A-Za-z0-9+.-]+://' -and $v -notmatch '^file:')) { return $false }
  }
  return $true
}

# D320 c: a raw InDesign file (alone, or the package zip it came in) to PDF/X-4 with desktop InDesign.
# Returns '' when $pdfOut is written, else a sentence for the customer. Links and fonts must all be in the package.
function Export-InDesign($src, $dir, $name, $pdfOut) {
  $pkg = Join-Path $dir 'pkg'
  New-Item -ItemType Directory -Force -Path $pkg | Out-Null
  $b = [IO.File]::ReadAllBytes($src)
  if ($b.Length -gt 3 -and $b[0] -eq 0x50 -and $b[1] -eq 0x4B) {
    $zipPath = Join-Path $dir 'package.zip'
    Move-Item -Force $src $zipPath
    $why = Expand-Package $zipPath $pkg
    if ($why) { return $why }
  } else {
    Move-Item -Force $src (Join-Path $pkg ([IO.Path]::GetFileNameWithoutExtension($name) + '.indd'))
  }
  $want = [IO.Path]::GetFileNameWithoutExtension($name)
  $docs = @(Get-ChildItem -LiteralPath $pkg -Recurse -Filter '*.indd' | Where-Object { $_.FullName -notmatch '\\Links\\' -and $_.Name -notlike '._*' -and $_.FullName -notmatch '__MACOSX' })
  $doc = $docs | Where-Object { $_.BaseName -eq $want } | Select-Object -First 1
  if (-not $doc) { $doc = $docs | Select-Object -First 1 }
  if (-not $doc) { return 'There is no InDesign file in the package.' }
  if (-not (Test-InddLinksLocal $doc.FullName)) { return "We couldn't make the PDF: $($doc.Name) links to files on a network or the web. Package it with its links and send it again." }
  # D327 b: an InDesign someone has open is shared. The document opens without a window, the settings changed here are
  # put back, and only an InDesign the exporter started itself is quit.
  $wasOpen = [bool](Get-Process -Name 'InDesign' -ErrorAction SilentlyContinue)
  # OI-296: the step a COM error came from is logged with it (an E_FAIL alone doesn't say where).
  $script:inddStep = 'start InDesign'
  $app = New-Object -ComObject $inddProgId
  $script:inddStep = 'settings'
  $interaction = $app.ScriptPreferences.UserInteractionLevel
  try {
  $app.ScriptPreferences.UserInteractionLevel = 1699640946   # never interact
  $checkAtOpen = $app.LinkingPreferences.CheckLinksAtOpen
  $app.LinkingPreferences.CheckLinksAtOpen = $false          # don't look links up while opening; the loop below checks paths first
  $script:inddStep = "open $($doc.Name) (InDesign $($app.Version), was open: $wasOpen)"
  try { $d = $app.Open($doc.FullName, $false) } catch { $app.LinkingPreferences.CheckLinksAtOpen = $checkAtOpen; throw }
  try {
    $script:inddStep = 'links'
    $bad = @()
    # OI-296: a packaged document still names the designer's own paths (D:\Jobs\...\Links\x.tif), not the copy in the
    # package, and CheckLinksAtOpen is off. Point each such link at the file of the same name in the package: the
    # document's own Links folder first, else one file of that name anywhere in the package (two or more = ambiguous).
    $docLinks = Join-Path $doc.DirectoryName 'Links'
    $pkgFiles = @(Get-ChildItem -LiteralPath $pkg -Recurse -File | Where-Object { $_.Name -notlike '._*' -and $_.FullName -notmatch '__MACOSX' })
    # D313 (OI-296 relink): only placed artwork is relinked. A placed InDesign file (.indd, .idms, .idml) has links of
    # its own that InDesign would follow, so it is never relinked or read and counts as not in the package.
    $assetExt = '.tif', '.tiff', '.jpg', '.jpeg', '.png', '.psd', '.eps', '.ai', '.pdf', '.gif', '.bmp', '.svg'
    for ($n = 1; $n -le $d.Links.Count; $n++) {
      $l = $d.Links.Item($n)
      if ([IO.Path]::GetExtension([string]$l.Name) -in '.indd', '.idms', '.idml') { $bad += $l.Name; continue }
      if (-not (Test-InPackage $l.FilePath $pkg)) {
        $same = @($pkgFiles | Where-Object { $_.Name -eq $l.Name -and $_.Extension -in $assetExt })
        $pick = $same | Where-Object { $_.DirectoryName -eq $docLinks } | Select-Object -First 1
        if (-not $pick -and $same.Count -eq 1) { $pick = $same[0] }
        if ($pick -and (Test-InPackage $pick.FullName $pkg)) {
          $script:inddStep = "relink $($l.Name)"
          $err = ''
          try { [void]$l.Relink($pick.FullName) } catch { $err = $_.Exception.Message }
          $l = $d.Links.Item($n)
          if (-not (Test-InPackage $l.FilePath $pkg)) {
            # OI-296 (12-22): the package test still failed after the relink above, and its error was swallowed. Try
            # again through InDesign's own script engine, which takes a File object; the path goes in as an argument,
            # never as script text.
            try { [void]$app.DoScript('app.documents.itemByID(arguments[0]).links.itemByID(arguments[1]).relink(File(arguments[2]))', 1246973031, @([int]$d.Id, [int]$l.Id, [string]$pick.FullName)) } catch { $err = "$err / script: $($_.Exception.Message)" }
            $l = $d.Links.Item($n)
          }
          if (-not (Test-InPackage $l.FilePath $pkg)) { Write-Log "relink $($l.Name) failed: $err (link still at $($l.FilePath))" }
          $script:inddStep = 'links'
        } elseif (-not $pick) { Write-Log "relink $($l.Name): $($same.Count) files of that name in the package, none picked" }
      }
      if (-not (Test-InPackage $l.FilePath $pkg)) { $bad += $l.Name }   # outside the package, a network path or a URL: never read
      elseif ($l.Status -eq 1819109747) { $bad += $l.Name }        # missing
      elseif ($l.Status -eq 1819242340) { [void]$l.Update() }      # out of date (times changed by the zip): read the file again
    }
    $script:inddStep = 'fonts'
    for ($n = 1; $n -le $d.Fonts.Count; $n++) {
      $f = $d.Fonts.Item($n)
      if ($f.Status -ne 1718831470) { $bad += $f.Name }            # not installed or substituted
    }
    if ($bad.Count) { return "We couldn't make the PDF: these aren't in the package: $((($bad | Select-Object -First 15) -join ', '))." }
    $script:inddStep = 'preset'
    $presetName = if ($cfg.indesignPreset) { $cfg.indesignPreset } else { '[PDF/X-4:2008]' }
    # A missing preset name falls back to any PDF/X-4 preset this InDesign has.
    $preset = $null
    for ($n = 1; $n -le $app.PDFExportPresets.Count; $n++) { $p = $app.PDFExportPresets.Item($n); if ($p.Name -eq $presetName) { $preset = $p; break }; if (-not $preset -and $p.Name -like '*PDF/X-4*') { $preset = $p } }
    if (-not $preset) { throw "no PDF export preset named $presetName" }
    $script:inddStep = "export with $($preset.Name)"
    $d.Export(1952403524, $pdfOut, $false, $preset)   # PDF
  } finally { $d.Close(1852776480); $app.LinkingPreferences.CheckLinksAtOpen = $checkAtOpen }   # don't save
  } finally {
    try { $app.ScriptPreferences.UserInteractionLevel = $interaction } catch {}
    try { if (-not $wasOpen -and $app.Documents.Count -eq 0) { $app.Quit(1852776480) } } catch {}   # quit without saving, only our own InDesign with no document open
  }
  if (-not (Test-Path $pdfOut)) { return "We couldn't make the PDF from $($doc.Name)." }
  return ''
}

# F-2300 (D630): every CLI run is processed by the CLI itself (EnforceInternal), never handed to PitStop Server's own
# job queue, so Drummond One work stays out of the production hot folders' queue. Config "processingMethod" can name
# another method for a test; anything but EnforceInternal is logged.
$procMethod = if ($cfg.processingMethod) { [string]$cfg.processingMethod } else { 'EnforceInternal' }
if ($procMethod -ne 'EnforceInternal' -and -not $InDesign) { Write-Log "processing method is $procMethod, not EnforceInternal" }

# F-2301: flattening settings (config "flatten": rasterVectorBalance, vectorResolution, gradientResolution).
# Flattening needs color management on; with no profiles named, PitStop's default Enfocus ICC profiles are used.
function Get-FlattenXml {
  $f = $cfg.flatten
  $bal = if ($f -and $f.rasterVectorBalance) { [int]$f.rasterVectorBalance } else { 75 }
  $vec = if ($f -and $f.vectorResolution) { [int]$f.vectorResolution } else { 1200 }
  $grad = if ($f -and $f.gradientResolution) { [int]$f.gradientResolution } else { 300 }
  "<cf:Flattening><cf:RasterVectorBalance>$bal</cf:RasterVectorBalance><cf:VectorResolution>$vec</cf:VectorResolution><cf:GradientResolution>$grad</cf:GradientResolution></cf:Flattening>"
}

# F-2309: color management for "Our press CMYK": RGB (sRGB when Windows has it) to the house CMYK profile, pictures
# perceptual, text and shapes relative colorimetric, with black point compensation.
function Get-HouseCmXml {
  $rgb = if (Test-Path $srgb) { "<cf:RGB>$(Esc $srgb)</cf:RGB>" } else { '' }
  $one = { param($intent) "<cf:Enabled>true</cf:Enabled><cf:RenderingIntent>$intent</cf:RenderingIntent><cf:SourceICCProfiles>$rgb<cf:CMYK>$(Esc $houseIcc)</cf:CMYK></cf:SourceICCProfiles><cf:TargetICCProfiles>$rgb<cf:CMYK>$(Esc $houseIcc)</cf:CMYK></cf:TargetICCProfiles>" }
  "<cf:ColorManagement><cf:Images>$(& $one 'Perceptual')</cf:Images><cf:OtherObjects>$(& $one 'Relative')</cf:OtherObjects><cf:UseBlackPointCompensation>true</cf:UseBlackPointCompensation></cf:ColorManagement>"
}

# One CLI run: a config XML with the mutators in order (action list first, then the preflight profile), the JSON
# report, and the output PDF for fix jobs. Returns the CLI exit code; preflight findings never make it nonzero.
# With -Flatten the file is flattened first (F-2301), then the mutators run.
# F-2303: with $reportPdf the run also writes PitStop's PDF report there. With -Image the input is a PNG or JPEG, made
# into a PDF by the same run (PitStop refuses TIFF there; the tiff tool makes its own PDF first).
function Invoke-PitStop($in, $out, $report, [string[]]$mutators, $taskReport, [switch]$Flatten, $reportPdf = $null, [switch]$Image, [switch]$HouseCmyk) {
  $m = ($mutators | ForEach-Object {
    if ($_ -match '\.eal$') { "<cf:ActionList>$(Esc $_)</cf:ActionList>" } else { "<cf:PreflightProfile>$(Esc $_)</cf:PreflightProfile>" }
  }) -join "`n    "
  $outXml = if ($out) { "<cf:OutputPDF><cf:OutputPath>$(Esc $out)</cf:OutputPath></cf:OutputPDF>" } else { '' }
  $inXml = if ($Image) { "<cf:InputImage><cf:InputPath>$(Esc $in)</cf:InputPath></cf:InputImage>" } else { "<cf:InputPDF><cf:InputPath>$(Esc $in)</cf:InputPath></cf:InputPDF>" }
  $tpl = if ($cfg.reportTemplate -and (Test-Path $cfg.reportTemplate)) { "<cf:ReportTemplatePath>$(Esc $cfg.reportTemplate)</cf:ReportTemplatePath>" } else { '' }
  $pdfRepXml = if ($reportPdf) { "<cf:ReportPDF><cf:ReportPath>$(Esc $reportPdf)</cf:ReportPath>$tpl</cf:ReportPDF>" } else { '' }
  $flatXml = if ($Flatten) { Get-FlattenXml } else { '' }
  $cmXml = if ($HouseCmyk) { Get-HouseCmXml } elseif ($Flatten) { '<cf:ColorManagement><cf:AllObjects><cf:Enabled>true</cf:Enabled><cf:SourceICCProfiles></cf:SourceICCProfiles></cf:AllObjects></cf:ColorManagement>' } else { '' }
  $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<cf:Configuration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:cf="http://www.enfocus.com/PitStop/25.03/PitStopServerCLI_Configuration.xsd">
  <cf:Versioning><cf:Version>15</cf:Version><cf:VersioningStrategy>BestEffort</cf:VersioningStrategy></cf:Versioning>
  <cf:Initialize><cf:ProcessingMethod>$procMethod</cf:ProcessingMethod></cf:Initialize>
  <cf:TaskReport><cf:TaskReportPath>$(Esc $taskReport)</cf:TaskReportPath></cf:TaskReport>
  <cf:Process>
    $inXml
    $outXml
    <cf:Reports>$pdfRepXml<cf:ReportJSON><cf:ReportPath>$(Esc $report)</cf:ReportPath><cf:MaxReportedNbItemsPerCategory>50</cf:MaxReportedNbItemsPerCategory><cf:MaxReportedNbOccurrencesPerItem>20</cf:MaxReportedNbOccurrencesPerItem></cf:ReportJSON></cf:Reports>
    $flatXml
    <cf:Mutators>
    $m
    </cf:Mutators>
    $cmXml
  </cf:Process>
</cf:Configuration>
"@
  $cfgFile = Join-Path (Split-Path $in) 'config.xml'
  [IO.File]::WriteAllText($cfgFile, $xml, (New-Object Text.UTF8Encoding $false))
  # F-2306 fix: the CLI only converts an image when -imageInput is on the command line, even with InputImage in the
  # config (without it: "Image type is not supported", library error 3035).
  $cliArgs = @('-config', "`"$cfgFile`"")
  if ($Image) { $cliArgs += '-imageInput' }
  return (Invoke-Native $cfg.cli $cliArgs (Join-Path (Split-Path $in) 'stderr.txt') (Join-Path (Split-Path $in) 'stdout.txt'))
}

# Page previews, PNG, 800 px wide, showing the bleed box, via the CLI's PDF-to-image task. Checking and rendering can't
# share one CLI run (error 103), so this is a second run. The CLI has no page range, so every page renders (small and
# fast) and the first few are sent.
function Get-Previews($pdf, $dir) {
  $pattern = Join-Path $dir 'preview_%1.png'
  $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<cf:Configuration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:cf="http://www.enfocus.com/PitStop/25.03/PitStopServerCLI_Configuration.xsd">
  <cf:Versioning><cf:Version>15</cf:Version><cf:VersioningStrategy>BestEffort</cf:VersioningStrategy></cf:Versioning>
  <cf:Initialize><cf:ProcessingMethod>EnforceInternal</cf:ProcessingMethod></cf:Initialize>
  <cf:ExportImage>
    <cf:InputPDF><cf:InputPath>$(Esc $pdf)</cf:InputPath></cf:InputPDF>
    <cf:OutputImages><cf:OutputPath>$(Esc $pattern)</cf:OutputPath><cf:SaveOptions FileType="PNG"><cf:Interlaced>false</cf:Interlaced></cf:SaveOptions></cf:OutputImages>
    <cf:RenderOptions>
      <cf:RenderType>Composite</cf:RenderType>
      <cf:RenderArea>BleedBox</cf:RenderArea>
      <cf:ImageDimensions><cf:Width>800</cf:Width></cf:ImageDimensions>
      <cf:IncludeEmptyPages>true</cf:IncludeEmptyPages>
      <cf:AntiAliasing>true</cf:AntiAliasing>
    </cf:RenderOptions>
  </cf:ExportImage>
</cf:Configuration>
"@
  $cfgFile = Join-Path $dir 'preview.xml'
  [IO.File]::WriteAllText($cfgFile, $xml, (New-Object Text.UTF8Encoding $false))
  $code = Invoke-Native $cfg.cli @('-config', "`"$cfgFile`"") (Join-Path $dir 'preview-stderr.txt') (Join-Path $dir 'preview-stdout.txt')
  if ($code -ne 0) { return @() }
  Get-ChildItem $dir -Filter 'preview_*.png' | Sort-Object { [int]($_.BaseName -replace '\D', '') }
}

# F-2304: proof pictures, JPEG, RGB, cut at the trim, 1600 px wide (config "jpegWidth"), every page; the first 12 are
# sent. For approval and sharing, not for printing. EnforceInternal like every run.
function Get-ProofImages($pdf, $dir) {
  $pattern = Join-Path $dir 'proof_%1.jpg'
  $w = if ($cfg.jpegWidth) { [int]$cfg.jpegWidth } else { 1600 }
  $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<cf:Configuration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:cf="http://www.enfocus.com/PitStop/25.03/PitStopServerCLI_Configuration.xsd">
  <cf:Versioning><cf:Version>15</cf:Version><cf:VersioningStrategy>BestEffort</cf:VersioningStrategy></cf:Versioning>
  <cf:Initialize><cf:ProcessingMethod>EnforceInternal</cf:ProcessingMethod></cf:Initialize>
  <cf:ExportImage>
    <cf:InputPDF><cf:InputPath>$(Esc $pdf)</cf:InputPath></cf:InputPDF>
    <cf:OutputImages><cf:OutputPath>$(Esc $pattern)</cf:OutputPath><cf:SaveOptions FileType="JPEG"><cf:Progressive>false</cf:Progressive><cf:CompressionLevel>Low</cf:CompressionLevel></cf:SaveOptions></cf:OutputImages>
    <cf:RenderOptions>
      <cf:RenderType>Composite</cf:RenderType>
      <cf:OutputColorSpace>DeviceRGB</cf:OutputColorSpace>
      <cf:RenderArea>TrimBox</cf:RenderArea>
      <cf:ImageDimensions><cf:Width>$w</cf:Width></cf:ImageDimensions>
      <cf:IncludeEmptyPages>true</cf:IncludeEmptyPages>
      <cf:AntiAliasing>true</cf:AntiAliasing>
    </cf:RenderOptions>
  </cf:ExportImage>
</cf:Configuration>
"@
  $cfgFile = Join-Path $dir 'proof.xml'
  [IO.File]::WriteAllText($cfgFile, $xml, (New-Object Text.UTF8Encoding $false))
  $code = Invoke-Native $cfg.cli @('-config', "`"$cfgFile`"") (Join-Path $dir 'proof-stderr.txt') (Join-Path $dir 'proof-stdout.txt')
  if ($code -ne 0) { Write-Log "proof pictures failed: $code"; return @() }
  @(Get-ChildItem $dir -Filter 'proof_*.jpg' | Sort-Object { [int]($_.BaseName -replace '\D', '') } | Select-Object -First 12)
}

# F-2306 fix: PitStop's own image-to-PDF step refuses TIFF on switch03 (library error 3035 for LZW and uncompressed
# TIFFs alike, with or without -imageInput; PNG and JPEG open), so the helper makes the PDF itself. Windows' image
# reader (WIC) decodes the TIFF one page at a time; CMYK stays CMYK (DeviceCMYK), gray stays gray, anything else becomes
# 8-bit RGB. Each page is one image at the size its own resolution gives (96 dpi when the file says none), zlib
# compressed, written before the next page is read. ICC profiles and alpha are dropped. At most 100 pages. A page over
# 300 MB of pixels (config "tiffMaxPageMB") or a file over 1,500 MB in all ("tiffMaxTotalMB") is refused before its
# pixels are read, so a small file that claims a huge size can't use up the server's memory.
if (-not ('DrummondPdfZ' -as [type])) {
Add-Type -TypeDefinition @'
public static class DrummondPdfZ {
  public static byte[] Zlib(byte[] d) {
    var ms = new System.IO.MemoryStream();
    ms.WriteByte(0x78); ms.WriteByte(0x9C);
    using (var z = new System.IO.Compression.DeflateStream(ms, System.IO.Compression.CompressionLevel.Optimal, true)) { z.Write(d, 0, d.Length); }
    uint a = 1, b = 0;
    for (int i = 0; i < d.Length; i++) { a = (a + d[i]) % 65521; b = (b + a) % 65521; }
    uint s = (b << 16) | a;
    ms.WriteByte((byte)(s >> 24)); ms.WriteByte((byte)(s >> 16)); ms.WriteByte((byte)(s >> 8)); ms.WriteByte((byte)s);
    return ms.ToArray();
  }
}
'@
}

function ConvertTo-ImagePdf($path, $out) {
  Add-Type -AssemblyName PresentationCore, WindowsBase
  $fs = [IO.File]::OpenRead($path)
  try {
    # No cache: pixels are decoded only when CopyPixels asks for them, one page at a time.
    $dec = [Windows.Media.Imaging.BitmapDecoder]::Create($fs, [Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [Windows.Media.Imaging.BitmapCacheOption]::None)
    $frames = @($dec.Frames | Select-Object -First 100)
    $read = {
      param($i, $limit)
      $f = $frames[$i]
      $name = $f.Format.ToString()
      if ($name -match 'Cmyk') { $fmt = [Windows.Media.PixelFormats]::Cmyk32; $space = 'DeviceCMYK'; $n = 4 }
      elseif ($name -match '^(Gray|BlackWhite)') { $fmt = [Windows.Media.PixelFormats]::Gray8; $space = 'DeviceGray'; $n = 1 }
      else { $fmt = [Windows.Media.PixelFormats]::Rgb24; $space = 'DeviceRGB'; $n = 3 }
      $w = [long]$f.PixelWidth; $h = [long]$f.PixelHeight
      Test-ImageSize $w $h $n $limit
      $src = if ($f.Format -eq $fmt) { $f } else { New-Object Windows.Media.Imaging.FormatConvertedBitmap($f, $fmt, $null, 0) }
      $bytes = New-Object byte[] ($w * $h * $n)
      $src.CopyPixels($bytes, [int]($w * $n), 0)
      [pscustomobject]@{ W = $w; H = $h; DpiX = $f.DpiX; DpiY = $f.DpiY; Space = $space; Bytes = $bytes }
    }
    Write-ImagePdf $frames.Count $read $out
  } finally { $fs.Dispose() }
}

# Throws before any pixels are read when a page is bigger than the caps allow. $limit.Left is what the file may still use.
function Test-ImageSize([long]$w, [long]$h, [int]$n, $limit) {
  $size = $w * $h * $n
  if ($w -lt 1 -or $h -lt 1 -or $w -gt 100000 -or $h -gt 100000) { throw "image page is $w x $h pixels" }
  if ($size -gt $limit.Page) { throw "image page needs $([math]::Round($size / 1MB)) MB, over the $([math]::Round($limit.Page / 1MB)) MB page cap" }
  if ($size -gt $limit.Left) { throw "image file needs more than the $([math]::Round($limit.Total / 1MB)) MB cap" }
  $limit.Left -= $size
}

# Writes a PDF with one image a page. $read is called with (page index, limit) for each page in turn and returns
# { W, H, DpiX, DpiY, Space, Bytes }; each page is written and let go before the next is read.
function Write-ImagePdf([int]$count, [scriptblock]$read, $out) {
  $pageMB = if ($cfg -and $cfg.tiffMaxPageMB) { [long]$cfg.tiffMaxPageMB } else { 300 }
  $totalMB = if ($cfg -and $cfg.tiffMaxTotalMB) { [long]$cfg.tiffMaxTotalMB } else { 1500 }
  $limit = @{ Page = $pageMB * 1MB; Total = $totalMB * 1MB; Left = $totalMB * 1MB }
  if ($count -lt 1) { throw 'image has no pages' }
  $fs = [IO.File]::Create($out)
  try {
    $enc = [Text.Encoding]::ASCII
    $offsets = New-Object 'System.Collections.Generic.List[long]'
    $put = { param($t) $b = $enc.GetBytes($t); $fs.Write($b, 0, $b.Length) }
    $obj = { param($t) $offsets.Add($fs.Position); & $put $t }
    $head = [byte[]](0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34, 0x0A, 0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A)
    $fs.Write($head, 0, $head.Length)
    $kids = (0..($count - 1) | ForEach-Object { "$(3 + 3 * $_) 0 R" }) -join ' '
    & $obj "1 0 obj`n<< /Type /Catalog /Pages 2 0 R >>`nendobj`n"
    & $obj "2 0 obj`n<< /Type /Pages /Kids [$kids] /Count $count >>`nendobj`n"
    for ($i = 0; $i -lt $count; $i++) {
      $p = & $read $i $limit
      $o = 3 + 3 * $i
      $dx = if ($p.DpiX -gt 1) { $p.DpiX } else { 96 }
      $dy = if ($p.DpiY -gt 1) { $p.DpiY } else { 96 }
      $pw = [math]::Round($p.W * 72 / $dx, 3).ToString([Globalization.CultureInfo]::InvariantCulture)
      $ph = [math]::Round($p.H * 72 / $dy, 3).ToString([Globalization.CultureInfo]::InvariantCulture)
      & $obj "$o 0 obj`n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $pw $ph] /Resources << /XObject << /Im0 $($o + 2) 0 R >> >> /Contents $($o + 1) 0 R >>`nendobj`n"
      $c = "q $pw 0 0 $ph 0 0 cm /Im0 Do Q"
      & $obj "$($o + 1) 0 obj`n<< /Length $($c.Length) >>`nstream`n$c`nendstream`nendobj`n"
      $z = [DrummondPdfZ]::Zlib($p.Bytes)
      & $obj "$($o + 2) 0 obj`n<< /Type /XObject /Subtype /Image /Width $($p.W) /Height $($p.H) /ColorSpace /$($p.Space) /BitsPerComponent 8 /Filter /FlateDecode /Length $($z.Length) >>`nstream`n"
      $p = $null
      $fs.Write($z, 0, $z.Length)
      $z = $null
      & $put "`nendstream`nendobj`n"
    }
    $xref = $fs.Position
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append("xref`n0 $($offsets.Count + 1)`n0000000000 65535 f `n")
    foreach ($off in $offsets) { [void]$sb.Append($off.ToString('0000000000') + " 00000 n `n") }
    [void]$sb.Append("trailer`n<< /Size $($offsets.Count + 1) /Root 1 0 R >>`nstartxref`n$xref`n%%EOF`n")
    & $put $sb.ToString()
  } finally { $fs.Dispose() }
}

# F-1498: what each rendered page holds, one letter a page: c (some color), k (black and grays only) or w (empty).
# Every 6th pixel each way is read; a pixel is color when its channels differ by more than 40, ink when its darkest
# channel is under 245. A page needs 0.1% color samples to count as color and 0.05% ink samples not to be empty, so
# anti-aliasing and a stray speck don't count.
function Get-PageColors($pngs) {
  Add-Type -AssemblyName System.Drawing
  $out = ''
  foreach ($png in $pngs) {
    $bmp = [System.Drawing.Bitmap]::FromFile($png.FullName)
    try {
      $n = 0; $color = 0; $ink = 0
      for ($y = 0; $y -lt $bmp.Height; $y += 6) {
        for ($x = 0; $x -lt $bmp.Width; $x += 6) {
          $p = $bmp.GetPixel($x, $y); $n++
          $hi = [Math]::Max($p.R, [Math]::Max($p.G, $p.B)); $lo = [Math]::Min($p.R, [Math]::Min($p.G, $p.B))
          if ($hi - $lo -gt 40) { $color++ }
          if ($lo -lt 245) { $ink++ }
        }
      }
      $ch = if ($n -and $color / $n -ge 0.001) { 'c' } elseif ($n -and $ink / $n -ge 0.0005) { 'k' } else { 'w' }
      $out += $ch
    } finally { $bmp.Dispose() }
  }
  $out
}

# OI-703 (Bart Walker 2026-12-14: total ink 280% preferred, 310% most): the most total ink on the first 12 pages, in
# percent, read from a 24 dpi CMYK render by Ghostscript. The darkest 0.1% of samples is skipped, so one stray pixel
# doesn't count. An estimate for staff only (small type is averaged away at this size); $null when it can't be read.
function Get-MaxInk($pdf, $dir) {
  if (-not ($cfg.ghostscript -and (Test-Path $cfg.ghostscript))) { return $null }
  $gsArgs = @('-dSAFER', '-dBATCH', '-dNOPAUSE', '-dQUIET', '-sDEVICE=tiff32nc', '-r24', '-dFirstPage=1', '-dLastPage=12', "-sOutputFile=`"$(Join-Path $dir 'ink%03d.tif')`"", "`"$pdf`"")
  $code = Invoke-Native $cfg.ghostscript $gsArgs (Join-Path $dir 'ink-stderr.txt')
  $tifs = @(Get-ChildItem -LiteralPath $dir -File -Filter 'ink*.tif' | Sort-Object Name | Select-Object -First 12)
  if ($code -ne 0 -or -not $tifs.Count) { return $null }
  Add-Type -AssemblyName PresentationCore, WindowsBase
  $hist = New-Object 'int[]' 1021
  $n = 0
  foreach ($t in $tifs) {
    $fs = [IO.File]::OpenRead($t.FullName)
    try {
      $dec = New-Object System.Windows.Media.Imaging.TiffBitmapDecoder($fs, [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
      $f = $dec.Frames[0]
      if ($f.Format -ne [System.Windows.Media.PixelFormats]::Cmyk32 -or $f.PixelWidth * $f.PixelHeight -gt 4000000) { continue }
      $stride = $f.PixelWidth * 4
      $buf = New-Object 'byte[]' ($stride * $f.PixelHeight)
      $f.CopyPixels($buf, $stride, 0)
      for ($i = 0; $i -lt $buf.Length; $i += 4) { $hist[$buf[$i] + $buf[$i + 1] + $buf[$i + 2] + $buf[$i + 3]]++; $n++ }
    } finally { $fs.Dispose() }
  }
  if (-not $n) { return $null }
  $skip = [Math]::Floor($n * 0.001)
  for ($v = 1020; $v -ge 0; $v--) { $skip -= $hist[$v]; if ($skip -lt 0) { return [int][Math]::Round($v * 100 / 255) } }
  return 0
}

# F-5453: a changed file over 40 MB (config "bigFromMB") goes to the portal in parts, one part in memory at a time, and the
# result names the parts; the portal takes at most 60 MB in one result. Returns the "bigfixed" text, or $null when the
# portal can't take parts (an older portal answers 404), and the file then goes with the result as before.
function Send-BigFile($id, $path) {
  $q = "id=$([Uri]::EscapeDataString($id))&claim=$($script:claim)"
  $start = $null
  foreach ($try in 1..3) {
    $code = 0; $why = ''
    try {
      $r = $client.PostAsync("$portal/api/pitstop/big?$q", (New-Object System.Net.Http.ByteArrayContent (,(New-Object byte[] 0)))).GetAwaiter().GetResult()
      $code = [int]$r.StatusCode
      if ($r.IsSuccessStatusCode) { $start = $r.Content.ReadAsStringAsync().Result | ConvertFrom-Json }
    } catch { $why = $_.Exception.Message }
    if ($start) { break }
    if ($code -eq 404) { Write-Log "big file for ${id}: this portal takes no parts"; return $null }
    if ($code -ge 400 -and $code -lt 500) { throw "big file for $id not accepted ($code)" }
    Write-Log "big file for $id try $try failed: $(if ($code) { $code } else { $why })"
    if ($try -lt 3) { Start-Sleep -Seconds (@(10, 30)[$try - 1]) }
  }
  if (-not $start) { throw "big file for $id not accepted after 3 tries" }
  $size = [int]$start.partSize
  if ($size -lt 5MB -or $size -gt 95MB) { return $null }
  $q += "&upload=$([Uri]::EscapeDataString([string]$start.upload))"
  $parts = New-Object System.Collections.ArrayList
  $fs = [IO.File]::OpenRead($path)
  try {
    $buf = New-Object byte[] $size
    $n = 0
    while ($fs.Position -lt $fs.Length) {
      $want = [int][Math]::Min([long]$size, $fs.Length - $fs.Position)
      $off = 0
      while ($off -lt $want) { $got = $fs.Read($buf, $off, $want - $off); if ($got -le 0) { throw 'the file ended early' }; $off += $got }
      $n++
      $etag = $null
      foreach ($try in 1..3) {
        $code = 0; $why = ''
        $body = New-Object System.Net.Http.ByteArrayContent($buf, 0, $want)
        try {
          $pr = $client.PutAsync("$portal/api/pitstop/big?$q&n=$n", $body).GetAwaiter().GetResult()
          $code = [int]$pr.StatusCode
          if ($pr.IsSuccessStatusCode) { $etag = [string]($pr.Content.ReadAsStringAsync().Result | ConvertFrom-Json).etag }
        } catch { $why = $_.Exception.Message } finally { $body.Dispose() }
        if ($etag) { break }
        if ($code -ge 400 -and $code -lt 500) { throw "part $n of $id not accepted ($code)" }
        Write-Log "part $n of $id try $try failed: $(if ($code) { $code } else { $why })"
        if ($try -lt 3) { Start-Sleep -Seconds (@(10, 30)[$try - 1]) }
      }
      if (-not $etag) { throw "part $n of $id not accepted after 3 tries" }
      [void]$parts.Add(@{ n = $n; etag = $etag })
    }
  } finally { $fs.Dispose() }
  Write-Log "job $id new file sent in $n parts ($([Math]::Round((Get-Item -LiteralPath $path).Length / 1MB)) MB)"
  return (@{ upload = [string]$start.upload; parts = @($parts) } | ConvertTo-Json -Compress -Depth 4)
}

function Send-Result($id, $status, $message, $files, $fields = @{}) {
  $bigFrom = if ($cfg.bigFromMB) { [int]$cfg.bigFromMB } else { 40 }
  if ($script:claim -and $files.fixed -and (Test-Path -LiteralPath $files.fixed) -and (Get-Item -LiteralPath $files.fixed).Length -gt $bigFrom * 1MB) {
    $big = Send-BigFile $id $files.fixed
    if ($big) { $files = $files.Clone(); $files.Remove('fixed'); $fields = $fields.Clone(); $fields.bigfixed = $big }
  }
  # Council 12-13: a network blip or a portal 5xx after a long run shouldn't lose the result: up to 3 tries, 10 and
  # 30 seconds apart. A 4xx (the claim is gone, or the body is refused) isn't retried.
  $url = "$portal/api/pitstop/result?id=$([Uri]::EscapeDataString($id))"
  # OI-706: name this claim, so a late result from an earlier claim of the same file is turned away by the portal.
  if ($script:claim) { $url += "&claim=$($script:claim)" }
  foreach ($try in 1..3) {
    # Windows PowerShell's HttpClient disposes what it sent, so each try builds the body again.
    $form = New-Object System.Net.Http.MultipartFormDataContent
    $form.Add((New-Object System.Net.Http.StringContent $status), 'status')
    $form.Add((New-Object System.Net.Http.StringContent ([string]$message)), 'message')
    foreach ($k in $fields.Keys) { $form.Add((New-Object System.Net.Http.StringContent ([string]$fields[$k])), $k) }
    foreach ($k in $files.Keys) {
      $path = $files[$k]
      if (-not $path -or -not (Test-Path $path)) { continue }
      $c = New-Object System.Net.Http.ByteArrayContent (,[IO.File]::ReadAllBytes($path))
      $form.Add($c, $k, (Split-Path $path -Leaf))
    }
    $code = 0; $why = ''
    try { $r = $client.PostAsync($url, $form).GetAwaiter().GetResult(); $code = [int]$r.StatusCode; $r.Dispose() } catch { $why = $_.Exception.Message } finally { $form.Dispose() }
    if ($code -ge 200 -and $code -lt 300) { return }
    if ($code -ge 400 -and $code -lt 500) { throw "result for $id not accepted ($code)" }
    Write-Log "result for $id try $try failed: $(if ($code) { $code } else { $why })"
    if ($try -lt 3) { Start-Sleep -Seconds (@(10, 30)[$try - 1]) }
  }
  throw "result for $id not accepted after 3 tries"
}

# F-1552: a fix job may name PitStop Server's own action lists to run ("fixes", in order). Each is found by file name in
# PitStop Server's library (config "stockActionLists", default the PitStop Server 26 English library); a name that
# isn't there is skipped and logged. With none found, the config "actionList" runs as before.
$stockRoot = if ($cfg.stockActionLists) { $cfg.stockActionLists } else { 'C:\Program Files\Enfocus\Enfocus PitStop Server 26\Resources\Action Lists' }
# F-2302 (D630): Drummond One's own copies of action lists (config "library", default D1-Library beside this script).
# A name found there wins over PitStop Server's stock library, and the live hot-folder lists are never read or changed.
$libraryRoot = if ($cfg.library) { $cfg.library } else { Join-Path $root 'D1-Library' }
$script:stockIndex = $null
function Find-StockLists([string[]]$names) {
  if ($null -eq $script:stockIndex) {
    $script:stockIndex = @{}
    if (Test-Path $libraryRoot) { Get-ChildItem -Path $libraryRoot -Recurse -File -Filter '*.eal' -ErrorAction SilentlyContinue | ForEach-Object { if (-not $script:stockIndex.ContainsKey($_.BaseName)) { $script:stockIndex[$_.BaseName] = $_.FullName } } }
    if (Test-Path $stockRoot) { Get-ChildItem -Path $stockRoot -Recurse -File -Filter '*.eal' -ErrorAction SilentlyContinue | ForEach-Object { if (-not $script:stockIndex.ContainsKey($_.BaseName)) { $script:stockIndex[$_.BaseName] = $_.FullName } } }
  }
  $found = @()
  foreach ($n in $names) { if ($script:stockIndex.ContainsKey($n)) { $found += [pscustomobject]@{ name = $n; path = $script:stockIndex[$n] } } else { Write-Log "fix list not found: $n" } }
  $found
}

# F-5450, F-5451: one Ghostscript run that writes a new PDF. Returns '' when done, else why not (for the log). A font that
# isn't in the file makes Ghostscript load one of its own, which can change the type's look: with -OwnFonts that is a
# stop, as "font: <the line>".
function Invoke-GsPdf([string]$in, [string]$out, [string[]]$settings, [string]$dir, [switch]$OwnFonts) {
  $said = Join-Path $dir 'gs-stdout.txt'
  $gsArgs = @('-dSAFER', '-dBATCH', '-dNOPAUSE', '-sDEVICE=pdfwrite', '-dAutoRotatePages=/None') + $settings + @("-sOutputFile=`"$out`"", "`"$in`"")
  $code = Invoke-Native $cfg.ghostscript $gsArgs (Join-Path $dir 'gs-stderr.txt') $said
  $lines = @(Get-Content -LiteralPath $said, (Join-Path $dir 'gs-stderr.txt') -ErrorAction SilentlyContinue)
  # Art it couldn't draw is left out of the new file, and it still ends with 0.
  $bad = $lines | Where-Object { $_ -match '\*\*\*\* Error|Output may be incorrect' } | Select-Object -First 1
  if ($bad) { return "damaged: $bad" }
  if ($OwnFonts) {
    $line = $lines | Where-Object { $_ -match '^\s*(Loading|Substituting|Can''t find).*font' } | Select-Object -First 1
    if ($line) { return "font: $line" }
  }
  if ($code -ne 0) { return "ghostscript ended with $code" }
  if (-not (Test-Path -LiteralPath $out) -or (Get-Item -LiteralPath $out).Length -lt 100) { return 'ghostscript made no file' }
  return ''
}

# Pure: true when a page's crop box cuts into its bleed (or, with no bleed box, into the page). Ghostscript leaves out art
# past the crop box, so an outlined copy of such a page would lose its bleed. $lines is what "-dPDFINFO" prints, one
# "Page n MediaBox: [..] CropBox: [..] BleedBox: [..] TrimBox: [..]" line a page. No page lines counts as cut too.
function Test-CropCuts([string[]]$lines) {
  $pages = 0
  foreach ($l in $lines) {
    if ($l -notmatch '^\s*Page \d+ MediaBox:') { continue }
    $pages++
    $box = @{}
    foreach ($m in [regex]::Matches($l, '(Media|Crop|Bleed)Box: \[([-\d. ]+)\]')) {
      $v = @($m.Groups[2].Value.Trim() -split '\s+' | ForEach-Object { [double]::Parse($_, [Globalization.CultureInfo]::InvariantCulture) })
      if ($v.Count -eq 4) { $box[$m.Groups[1].Value] = @([Math]::Min($v[0], $v[2]), [Math]::Min($v[1], $v[3]), [Math]::Max($v[0], $v[2]), [Math]::Max($v[1], $v[3])) }
    }
    if (-not $box.Media) { return $true }
    if (-not $box.Crop) { continue }
    $need = if ($box.Bleed) { $box.Bleed } else { $box.Media }
    if ($box.Crop[0] -gt $need[0] + 0.5 -or $box.Crop[1] -gt $need[1] + 0.5 -or $box.Crop[2] -lt $need[2] - 0.5 -or $box.Crop[3] -lt $need[3] - 0.5) { return $true }
  }
  return ($pages -eq 0)
}

# F-5454: the InDesign job the exporter is working on, or $null: { job, claim, dir, until }.
$script:indd = $null
# $ready: an InDesign job whose PDF is due (its work folder is there already); it goes on from where Start-Handoff left it.
function Invoke-Job($job, $ready = $null) {
  # Council 12-13: the job id names a folder that is deleted afterwards, and the file URL gets the helper's secret, so
  # both are checked: an id of letters, digits, _ and - only, and a file on this helper's own portal over HTTPS.
  $jid = [string]$job.id
  $script:claim = if ([string]$job.claim -match '^[0-9a-f]{1,64}$') { [string]$job.claim } else { '' }
  if ($jid -notmatch '^[A-Za-z0-9_-]{1,64}$') { Write-Log "job refused: bad id"; return }
  if (-not ([string]$job.file).StartsWith("$portal/api/pitstop/file", [StringComparison]::OrdinalIgnoreCase) -or $portal -notmatch '^https://') {
    Write-Log "job $jid refused: file is not on $portal"
    try { Send-Result $jid 'error' "We couldn't fetch this file. Prepress will take a look." @{} } catch {}
    return
  }
  $dir = Join-Path $work $jid
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $waiting = $false
  try {
    $in = Join-Path $dir 'input.pdf'
    if (-not $ready) {
      $bytes = $client.GetByteArrayAsync($job.file).Result
      [IO.File]::WriteAllBytes($in, $bytes)
      $bytes = $null
    }
    $report = Join-Path $dir 'report.json'
    $task = Join-Path $dir 'task.xml'
    $fix = $job.mode -eq 'fix'
    $tool = $job.mode -eq 'tool'
    $out = if ($fix -or $tool) { Join-Path $dir 'fixed.pdf' } else { $null }
    $mutators = @()
    $applied = @()
    $flatten = $false
    $image = $false
    $gwg = $false
    $houseCm = $false
    if ($fix -and $job.fixes) { $applied = @(Find-StockLists @($job.fixes)) }
    if ($fix) { if ($applied.Count) { $mutators += @($applied | ForEach-Object { $_.path }) } else { $mutators += $cfg.actionList } }
    if ($tool -and $job.tool -eq 'indd') {
      if (-not $ready) {
        $src = Join-Path $dir 'input.src'
        Move-Item -Force $in $src
        $why = Start-Handoff $job.id $src $job.name
        if (-not $why) {
          $script:indd = [pscustomobject]@{ job = $job; claim = $script:claim; dir = $dir; until = (Get-Date).AddMinutes(15) }
          $waiting = $true
          return
        }
      } else { $why = Receive-Handoff $job.id $in }
      if ($why) { Send-Result $job.id 'error' $why @{}; Write-Log "job $($job.id) indesign: $why"; return }
    } elseif ($tool -and $job.tool -eq 'topdf') {
      # F-1505: the file is EPS or PostScript: Ghostscript makes the PDF, which is then checked like any PDF.
      $src = Join-Path $dir 'input.src'
      Move-Item -Force $in $src
      $gsCode = Invoke-Native $cfg.ghostscript @('-dSAFER', '-dBATCH', '-dNOPAUSE', '-dQUIET', '-sDEVICE=pdfwrite', '-dEPSCrop', '-dPDFSETTINGS=/prepress', "-sOutputFile=`"$in`"", "`"$src`"") (Join-Path $dir 'gs-stderr.txt')
      if ($gsCode -ne 0 -or -not (Test-Path $in)) {
        Send-Result $job.id 'error' "We couldn't turn this file into a PDF. Prepress will take a look." @{}
        Write-Log "job $($job.id) ghostscript failed: $gsCode"
        return
      }
    } elseif ($tool -and $job.tool -eq 'seps') {
      # F-2157: separations and ink coverage. Ghostscript's tiffsep writes one 8-bit gray TIFF per plate a page (0 is
      # full ink), PackBits-compressed, at 36 dpi, for the first 6 pages; the portal draws them and adds them up in the browser.
      # The file isn't changed and isn't preflighted again.
      $sepArgs = @('-dSAFER', '-dBATCH', '-dNOPAUSE', '-dQUIET', '-sDEVICE=tiffsep', '-r36', '-sCompression=pack', '-dFirstPage=1', '-dLastPage=6', "-sOutputFile=`"$(Join-Path $dir 'sep%03d.tif')`"", "`"$in`"")
      $gsCode = Invoke-Native $cfg.ghostscript $sepArgs (Join-Path $dir 'gs-stderr.txt')
      $plates = @(Get-ChildItem -LiteralPath $dir -File -Filter 'sep*.tif' | Where-Object { $_.Name -match '^sep\d{3}\(.+\)\.tif$' } | Sort-Object Name | Select-Object -First 48)
      if ($gsCode -ne 0 -or -not $plates.Count) {
        Send-Result $job.id 'error' "We couldn't read this file's separations. Prepress will take a look." @{}
        Write-Log "job $($job.id) separations failed: $gsCode"
        return
      }
      $files = @{}
      $fields = @{}
      $i = 0
      foreach ($p in $plates) {
        if ($p.Name -notmatch '^sep(\d{3})\((.+)\)\.tif$') { continue }
        $i++
        $files["plate$i"] = $p.FullName
        $fields["plateinfo$i"] = "$([int]$Matches[1])|$($Matches[2])"
      }
      Send-Result $job.id 'ok' '' $files $fields
      Write-Log "job $($job.id) separations: $i plates"
      return
    } elseif ($tool -and $job.tool -eq 'outline') {
      # F-5450: type becomes shapes; page boxes, spot colors, overprint and pictures stay as they are. Then it's checked.
      $src = Join-Path $dir 'input.src'
      Move-Item -Force $in $src
      $boxes = Join-Path $dir 'gs-boxes.txt'
      $null = Invoke-Native $cfg.ghostscript @('-dSAFER', '-dBATCH', '-dNOPAUSE', '-dNODISPLAY', '-dPDFINFO', "`"$src`"") (Join-Path $dir 'gs-stderr.txt') $boxes
      $why = if (Test-CropCuts @(Get-Content -LiteralPath $boxes, (Join-Path $dir 'gs-stderr.txt') -ErrorAction SilentlyContinue)) { 'cropped: the crop box cuts into the bleed, or the boxes could not be read' } else { '' }
      if (-not $why) { $why = Invoke-GsPdf $src $in @('-dNoOutputFonts', '-dColorConversionStrategy=/LeaveColorUnchanged', '-dPreserveOverprintSettings=true',
        '-dDownsampleColorImages=false', '-dDownsampleGrayImages=false', '-dDownsampleMonoImages=false',
        '-dAutoFilterColorImages=false', '-dAutoFilterGrayImages=false', '-dColorImageFilter=/FlateEncode', '-dGrayImageFilter=/FlateEncode') $dir -OwnFonts }
      if ($why) {
        $say = if ($why.StartsWith('font:')) { "A font this file uses isn't in the file, so its type can't be turned into outlines. Export the PDF again with all fonts embedded." } elseif ($why.StartsWith('cropped:')) { "This PDF is cropped, so its outlined copy would lose its bleed. Export it again without cropping the pages." } else { "We couldn't turn this file's type into outlines. Prepress will take a look." }
        Send-Result $job.id 'error' $say @{}
        Write-Log "job $($job.id) outline: $why"
        return
      }
    } elseif ($tool -and $job.tool -eq 'small') {
      # F-5451: pictures at 150 ppi in screen colors, cut at the trim (the crop box on a page with no trim
      # box). To look at and send: it isn't checked.
      $small = Join-Path $dir 'small.pdf'
      $why = Invoke-GsPdf $in $small @('-dPDFSETTINGS=/ebook', '-sColorConversionStrategy=sRGB', '-dUseCropBox', '-dUseTrimBox') $dir
      if (-not $why -and (Get-Item -LiteralPath $small).Length -ge (Get-Item -LiteralPath $in).Length) { $why = 'no smaller' }
      if ($why) {
        $say = if ($why -eq 'no smaller') { "This file is already about as small as it can be." } else { "We couldn't make a small copy of this file. Prepress will take a look." }
        Send-Result $job.id 'error' $say @{}
        Write-Log "job $($job.id) small copy: $why"
        return
      }
      Send-Result $job.id 'ok' '' @{ fixed = $small } @{}
      Write-Log "job $($job.id) small copy: $((Get-Item -LiteralPath $in).Length) to $((Get-Item -LiteralPath $small).Length) bytes"
      return
    } elseif ($tool -and $job.tool -eq 'flatten') {
      # F-2301: transparency flattened by the CLI, then checked against the profile like any tool's copy.
      $flatten = $true
    } elseif ($tool -and $job.tool -eq 'jpeg') {
      # F-2304: proof pictures only; the file isn't changed and isn't checked again.
      $jpgs = @(Get-ProofImages $in $dir)
      if (-not $jpgs.Count) {
        Send-Result $job.id 'error' "We couldn't make pictures of this file. Prepress will take a look." @{}
        return
      }
      $files = @{}
      $i = 0
      foreach ($j in $jpgs) { $i++; $files["picture$i"] = $j.FullName }
      Send-Result $job.id 'ok' '' $files @{}
      Write-Log "job $($job.id) proof pictures: $i"
      return
    } elseif ($tool -and $job.tool -eq 'tiff') {
      # F-2306: the helper makes the TIFF into a PDF (ConvertTo-ImagePdf), then it's checked like any PDF.
      $src = Join-Path $dir 'input.tif'
      Move-Item -Force $in $src
      try { ConvertTo-ImagePdf $src $in } catch { Remove-Item -Force $in -ErrorAction SilentlyContinue; Write-Log "job $($job.id) tiff read: $($_.Exception.Message)" }
      if (-not (Test-Path $in) -or (Get-Item $in).Length -lt 100) {
        Send-Result $job.id 'error' "We couldn't turn this picture into a PDF. Prepress will take a look." @{}
        return
      }
    } elseif ($tool -and $job.tool -eq 'gwg') {
      # F-2305: checked against the print standard's profile instead of ours; the file isn't changed.
      $gwg = $true
    } elseif ($tool -and $job.tool -eq 'housecmyk' -and $houseLists.Count -and (Test-Path $houseIcc)) {
      # F-2309: the stock lists with the house CMYK profile as the run's target.
      $mutators += $houseLists
      $houseCm = $true
    } elseif ($tool) {
      # The tool's action lists (config "tools", one array per tool name). A tool that isn't set up here is an error,
      # so the customer is told rather than given an unchanged copy.
      $lists = if ($cfg.tools) { $cfg.tools.($job.tool) } else { $null }
      if (-not $lists) {
        Send-Result $job.id 'error' "That tool isn't set up yet. Prepress will take a look." @{}
        Write-Log "job $($job.id) tool $($job.tool) has no action lists"
        return
      }
      $mutators += $lists
    }
    $mutators += $(if ($gwg) { $gwgProfile } else { $cfg.profile })
    $repPdf = if ($cfg.noReportPdf) { $null } else { Join-Path $dir 'report.pdf' }
    $code = Invoke-PitStop $in $out $report $mutators $task -Flatten:$flatten -reportPdf $repPdf -Image:$image -HouseCmyk:$houseCm
    if ($code -ne 0) {
      $err = (Get-Content (Join-Path $dir 'stderr.txt') -ErrorAction SilentlyContinue | Where-Object { $_ } | Select-Object -Last 1)
      # Council 12-13: the customer sees plain words; the code and the CLI's own message stay in the log.
      $msg = if ($code -eq -999) { "This file took too long to check. Prepress will take a look." } else { "We couldn't check this file automatically. Prepress will take a look." }
      Send-Result $job.id 'error' $msg @{}
      Write-Log "job $($job.id) failed: $code $err"
      return
    }
    if ($image -and -not (Test-Path $out)) {
      Send-Result $job.id 'error' "We couldn't turn this picture into a PDF. Prepress will take a look." @{}
      Write-Log "job $($job.id) image to PDF made no file"
      return
    }
    if ($out -and -not (Test-Path $out)) { Copy-Item $in $out }
    $files = @{ report = $report }
    if ($repPdf -and (Test-Path $repPdf)) { $files.reportpdf = $repPdf }
    if ($fix -or ($tool -and -not $gwg)) { $files.fixed = $out }   # a gwg check changes nothing, so nothing goes back
    $pngs = @(Get-Previews $(if ($fix -or $tool) { $out } else { $in }) $dir)
    $i = 0
    foreach ($p in ($pngs | Select-Object -First $(if ([int]$cfg.maxPreviews -gt 0) { [int]$cfg.maxPreviews } else { 4 }))) { $i++; $files["preview$i"] = $p.FullName }
    $fields = @{}
    if ($applied.Count) { $fields.applied = (@($applied | ForEach-Object { $_.name }) -join '|') }
    try { if ($pngs.Count) { $fields.pages = Get-PageColors $pngs } } catch { Write-Log "job $($job.id) page read: $($_.Exception.Message)" }
    try { $ink = Get-MaxInk $(if ($fix -or $tool) { $out } else { $in }) $dir; if ($null -ne $ink) { $fields.maxink = [string]$ink } } catch { Write-Log "job $($job.id) ink read: $($_.Exception.Message)" }
    Send-Result $job.id 'ok' '' $files $fields
    Write-Log "job $($job.id) $($job.mode) done, $i previews"
  } catch {
    Write-Log "job $($job.id) error: $($_.Exception.Message)"
    try { Send-Result $job.id 'error' 'The preflight helper hit a problem with this file.' @{} } catch {}
  } finally {
    if (-not $cfg.keepWork -and -not $waiting) { Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue }
  }
}

# The InDesign exporter: no portal, no secret. Every few seconds it touches work\alive.txt and takes the next job the
# PitStop helper left in in\<id> (input.src + job.json), and writes out\<id>\output.pdf and then result.json.
if ($InDesign) {
  Write-Log "InDesign exporter started, hand-off $handoff"
  do {
    try {
      Set-Content -Path (Join-Path $work 'alive.txt') -Value ((Get-Date).ToUniversalTime().ToString('u'))
      # A result the PitStop helper has taken (its in\<id> is gone) is the exporter's to remove.
      Get-ChildItem -LiteralPath (Join-Path $handoff 'out') -Directory -ErrorAction SilentlyContinue |
        Where-Object { -not (Test-Path -LiteralPath (Join-Path $handoff "in\$($_.Name)")) -and ((Get-Date) - $_.CreationTime).TotalSeconds -gt 30 } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
      # The exporter may only read in\<id> (the PitStop helper removes it), so it copies the job into work\<id>. A job with
      # an out\<id>\result.json is done; an out\<id> without one was cut short (the exporter stopped mid-job), so it runs again.
      $next = Get-ChildItem -LiteralPath (Join-Path $handoff 'in') -Directory -ErrorAction SilentlyContinue | Where-Object { -not (Test-Path -LiteralPath (Join-Path $handoff "out\$($_.Name)\result.json")) } | Sort-Object LastWriteTime | Select-Object -First 1
      if ($next) {
        $key = $next.Name
        $dir = Join-Path $work $key
        Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Copy-Item -LiteralPath (Join-Path $next.FullName 'input.src'), (Join-Path $next.FullName 'job.json') -Destination $dir
        $outDir = Join-Path $handoff "out\$key"
        Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
        $why = ''
        $script:inddStep = 'read job'
        try {
          $jobName = [string](Get-Content -Raw (Join-Path $dir 'job.json') | ConvertFrom-Json).name
          $pdf = Join-Path $dir 'output.pdf'
          $why = Export-InDesign (Join-Path $dir 'input.src') $dir $jobName $pdf
          if (-not $why) { Copy-Item -Force $pdf (Join-Path $outDir 'output.pdf') }
        } catch { $why = "We couldn't make the PDF from your InDesign file. Prepress will take a look."; Write-Log "job $key error at $($script:inddStep): $($_.Exception.Message)" }
        @{ why = $why } | ConvertTo-Json -Compress | Set-Content -Encoding UTF8 (Join-Path $outDir 'result.json')
        Write-Log "job $key $(if ($why) { "indesign: $why" } else { 'PDF made' })"
        if (-not $cfg.keepWork) { Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue }
        continue
      }
    } catch { Write-Log "exporter error: $($_.Exception.Message)" }
    if (-not $Once) { Start-Sleep -Seconds 5 }
  } while (-not $Once)
  return
}

# F-1561 (D635): replace this file with the portal's copy when the portal names a different one and its release
# signature checks out, then run the new copy in this process's place (the task keeps one process tree, so stopping
# the task stops it). A copy that fails a check is not tried again for an hour.
$selfSha = Get-Sha256Hex ([IO.File]::ReadAllBytes($PSCommandPath))
$script:updateRetryAt = [datetime]::MinValue
function Update-FromPortal([string]$want) {
  if ($cfg.autoUpdate -eq $false -or -not $releaseKey -or $want -notmatch '^[0-9a-f]{64}$' -or $want -eq $selfSha -or (Get-Date) -lt $script:updateRetryAt) { return }
  $script:updateRetryAt = (Get-Date).AddHours(1)
  $got = Get-PortalScript $client $portal
  $why = if ($got.Sha -ne $want) { 'the script did not match the one the portal named' }
    elseif (-not (Test-ReleaseSignature $got.Sha $got.SignedAt $got.Signature)) { 'its release signature did not check out' }
    elseif ([long]$got.SignedAt -le (Get-SignedAt $PSCommandPath)) { 'it is not newer than the copy running now' }
    else { '' }
  if ($why) { Write-Log "auto-update skipped ($($got.Sha.Substring(0,8))): $why; trying again in an hour"; return }
  $me = $PSCommandPath
  Copy-Item -Force -LiteralPath $me "$me.before-update"
  [IO.File]::WriteAllBytes($me, $got.Bytes)
  Set-Content -LiteralPath "$me.signed-at" -Value $got.SignedAt -Encoding ASCII
  Write-Log "auto-update: script $($selfSha.Substring(0,8)) -> $($got.Sha.Substring(0,8)) (signed $($got.SignedAt)); running the new copy"
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $me -ConfigPath $ConfigPath
  exit $LASTEXITCODE
}

Write-Log "helper started, portal $portal"
# Council 12-13: a job cut short (the task stopped mid-run) leaves its work folder behind; none is in use at start.
Get-ChildItem -LiteralPath $work -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^[A-Za-z0-9_-]{1,64}$' } | ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
$pollSeconds = if ([int]$cfg.pollSeconds -gt 0) { [int]$cfg.pollSeconds } else { 15 }
do {
  try { Sync-Exporter } catch { Write-Log "exporter setup error: $($_.Exception.Message)" }
  if ($script:indd -and (Test-HandoffDone $script:indd.job.id $script:indd.until)) {
    # F-5454: the exporter has answered (or ran out of time): finish that file under its own claim.
    $d = $script:indd; $script:indd = $null
    Invoke-Job $d.job $d
  }
  # Not while a job is with the exporter: a long export doesn't touch alive.txt, and isn't quiet.
  if ($script:exporterOk -and -not $script:indd) { try { Restore-Exporter } catch { Write-Log "exporter restart error: $($_.Exception.Message)" } }
  # One InDesign job, on its own lane, while the exporter is alive; then always one ordinary job, so an
  # InDesign backlog never holds up regular PDF checks.
  $busy = $false
  if ($inddClient -and -not $script:indd -and $script:exporterOk -and (Test-ExporterAlive)) {
    try {
      $ir = $inddClient.GetAsync("$portal/api/pitstop/next?only=indd").Result
      if ([int]$ir.StatusCode -eq 200) { Invoke-Job ($ir.Content.ReadAsStringAsync().Result | ConvertFrom-Json); $busy = $true }
    } catch { Write-Log "indesign poll error: $($_.Exception.Message)" }
  }
  try {
    # F-5454: names the InDesign job still being made, so the portal keeps its claim open.
    $holding = if ($script:indd -and $script:indd.claim) { "?holding=$($script:indd.job.id)&claim=$($script:indd.claim)" } else { '' }
    $r = $client.GetAsync("$portal/api/pitstop/next$holding").Result
    if ([int]$r.StatusCode -eq 200) {
      $job = $r.Content.ReadAsStringAsync().Result | ConvertFrom-Json
      Invoke-Job $job
      continue   # ask again right away while work is waiting
    } elseif ([int]$r.StatusCode -eq 204) {
      $v = $null
      if (-not $Once -and -not $script:indd -and $r.Headers.TryGetValues('X-Helper-Script', [ref]$v)) {
        try { Update-FromPortal ([string]@($v)[0]) } catch { Write-Log "auto-update error: $($_.Exception.Message)" }
      }
    } else {
      Write-Log "portal answered $([int]$r.StatusCode)"
    }
  } catch { Write-Log "poll error: $($_.Exception.Message)" }
  if ($busy) { continue }
  if ($script:indd) { Start-Sleep -Seconds 3 } elseif (-not $Once) { Start-Sleep -Seconds $pollSeconds }
} while (-not $Once -or $script:indd)
