# Checks the wave 3 file tools without PitStop, InDesign or the portal: sending a big file in parts (F-5453), the
# InDesign job that no longer holds up other files (F-5454) and, with -Ghostscript <path> -Pdf <file>, outlined type
# (F-5450) and the small copy (F-5451). Works in its own temporary folder.
# Run: powershell -ExecutionPolicy Bypass -File pitstop-helper\Test-FileTools.ps1 [-Ghostscript gswin64c.exe -Pdf file.pdf]
param([string]$Ghostscript, [string]$Pdf, [string]$NoFontPdf, [string]$CroppedPdf)
$ErrorActionPreference = 'Stop'
$errs = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'PitStopHelper.ps1'), [ref]$null, [ref]$errs)
if ($errs) { throw "FAIL: the helper doesn't parse: $($errs[0].Message)" }
foreach ($n in 'Invoke-Native', 'Invoke-GsPdf', 'Test-CropCuts', 'Send-BigFile', 'Send-Result', 'Test-HandoffDone', 'Invoke-Job') {
  Invoke-Expression $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $n }, $true)[0].Extent.Text
}
Add-Type -AssemblyName System.Net.Http
function Write-Log($m) { $script:log += $m }
function Check($what, $got, $want) { if ("$got" -ne "$want") { throw "FAIL: $what - got '$got', want '$want'; last log: $(@($script:log)[-1])" }; "ok: $what" }
$tmp = Join-Path ([IO.Path]::GetTempPath()) "dfile-test-$([Guid]::NewGuid().ToString('N'))"
[void][IO.Directory]::CreateDirectory($tmp)
$script:log = @(); $script:runMinutes = 2; $script:claim = 'abc123'
$portal = 'https://portal.test'
$cfg = [pscustomobject]@{ bigFromMB = 1; ghostscript = $Ghostscript; keepWork = $false; profile = 'p.ppp'; noReportPdf = $true; maxPreviews = 1 }

# A portal stand-in: answers from $script:answers by method and path, and keeps what it was sent.
function New-Answer([int]$code, [string]$json) { $m = New-Object System.Net.Http.HttpResponseMessage ([Net.HttpStatusCode]$code); $m.Content = New-Object System.Net.Http.StringContent $json; [Threading.Tasks.Task[System.Net.Http.HttpResponseMessage]]::FromResult($m) }
$client = New-Object psobject
$client | Add-Member ScriptMethod PostAsync { param($u, $c)
  if ($u -match '/big\?') { if ($script:noBig) { return New-Answer 404 '{}' }; if ($script:failStart) { $script:failStart = $false; return New-Answer 503 '{}' }; return New-Answer 200 '{"upload":"up/1+a=","partSize":5242880}' }
  $script:posted = $c.ReadAsStringAsync().Result; $script:postedTo = $u; $c.Dispose()
  if ($script:failResult) { $script:failResult = $false; return New-Answer 502 '{}' }; New-Answer 200 '{"ok":true}' }
$client | Add-Member ScriptMethod PutAsync { param($u, $c)
  $n = [int]([regex]::Match($u, '&n=(\d+)').Groups[1].Value)
  if ($script:failOnce -eq $n) { $script:failOnce = 0; return New-Answer 502 '{}' }
  $b = $c.ReadAsByteArrayAsync().Result; $script:parts += , @($n, $b.Length); $script:joined.Write($b, 0, $b.Length); New-Answer 200 "{`"n`":$n,`"etag`":`"e$n`"}" }
$client | Add-Member ScriptMethod GetByteArrayAsync { param($u) [Threading.Tasks.Task[byte[]]]::FromResult([byte[]](1..200)) }
function Start-Sleep { }

try {
  $big = Join-Path $tmp 'big.pdf'
  $bytes = New-Object byte[] (12MB + 7); (New-Object Random 1).NextBytes($bytes); [IO.File]::WriteAllBytes($big, $bytes)
  $script:parts = @(); $script:joined = New-Object IO.MemoryStream; $script:failOnce = 2; $script:failStart = $true; $script:failResult = $true
  Send-Result '7' 'ok' '' @{ fixed = $big } @{ pages = 'c' }
  Check 'a big file goes in parts of the size the portal asks for' (($parts | ForEach-Object { "$($_[0]):$($_[1])" }) -join ' ') '1:5242880 2:5242880 3:2097159'
  $sha = [Security.Cryptography.SHA256]::Create()
  Check 'and arrives whole, a failed part sent again' ([BitConverter]::ToString($sha.ComputeHash($joined.ToArray()))) ([BitConverter]::ToString($sha.ComputeHash($bytes)))
  Check 'the result names the parts, in order' ($posted -match '"n":1.*"n":2.*"n":3|"etag":"e1".*"etag":"e2".*"etag":"e3"') $true
  Check 'and does not carry the file too' ($posted.Length -lt 2000) $true
  Check 'the start, a part and the result were each sent again after a failure' @($log | Where-Object { $_ -match 'try 1 failed' }).Count 3
  $script:noBig = $true
  Send-Result '7' 'ok' '' @{ fixed = $big } @{}
  Check 'a portal that takes no parts gets the file as before' ($posted.Length -gt 5MB) $true

  $page = 'Page 1 MediaBox: [0 0 450 320] CropBox: [{0}] BleedBox: [16 16 434 304] TrimBox: [25 25 425 295]'
  Check 'a crop box on the trim cuts the bleed' (Test-CropCuts @($page -f '25 25 425 295')) $true
  Check 'a crop box on the bleed does not' (Test-CropCuts @('File has 1 page.', ($page -f '16 16 434 304'))) $false
  Check 'no crop box does not' (Test-CropCuts @('Page 1 MediaBox: [0 0 450 320] TrimBox: [25 25 425 295]')) $false
  Check 'a crop with no bleed box counts as cut' (Test-CropCuts @('Page 1 MediaBox: [0 0 450 320] CropBox: [100 60 300 210]')) $true
  Check 'unread boxes count as cut' (Test-CropCuts @()) $true

  # The InDesign job: handed over, left with the exporter, then finished under its own claim.
  $work = Join-Path $tmp 'work'; $handoff = Join-Path $tmp 'hand'; $script:indd = $null; $script:sent = @()
  function Start-Handoff { '' }
  function Receive-Handoff($id, $pdfOut) { [IO.File]::WriteAllBytes($pdfOut, [byte[]](1..150)); '' }
  function Invoke-PitStop($in, $out, $report) { if ($out) { Copy-Item $in $out }; '{}' | Set-Content $report; 0 }
  function Get-Previews { @() }
  function Get-MaxInk { $null }
  function Send-Result($id, $status, $message, $files, $fields = @{}) { $script:said = $message; $script:sent += "${id}:${status}:$($script:claim):$([bool]($files.fixed -and (Test-Path $files.fixed)))" }
  $job = [pscustomobject]@{ id = '9'; claim = 'aa11'; name = 'a.indd'; mode = 'tool'; tool = 'indd'; file = "$portal/api/pitstop/file?id=9" }
  Invoke-Job $job
  Check 'an InDesign job is handed over and nothing is sent yet' "$($script:indd.claim) $($sent.Count) $(Test-Path (Join-Path $work '9'))" 'aa11 0 True'
  Check 'it is not done before the exporter answers' (Test-HandoffDone '9' (Get-Date).AddMinutes(15)) $false
  Check 'it is done when its time is up' (Test-HandoffDone '9' (Get-Date).AddMinutes(-1)) $true
  Invoke-Job ([pscustomobject]@{ id = '10'; claim = 'bb22'; name = 'b.pdf'; mode = 'check'; file = "$portal/api/pitstop/file?id=10" })
  Check 'another file is checked meanwhile, under its own claim' "$($sent[-1])" '10:ok:bb22:False'
  $d = $script:indd; $script:indd = $null
  Invoke-Job $d.job $d
  Check 'then the InDesign file finishes under its own claim' "$($sent[-1])" '9:ok:aa11:True'
  Check 'and its work folder is removed' (Test-Path (Join-Path $work '9')) $false

  if ($Ghostscript -and $CroppedPdf) {
    $script:src = $CroppedPdf
    $client | Add-Member -Force ScriptMethod GetByteArrayAsync { param($u) [Threading.Tasks.Task[byte[]]]::FromResult([IO.File]::ReadAllBytes($script:src)) }
    Invoke-Job ([pscustomobject]@{ id = '12'; claim = 'dd44'; name = 'd.pdf'; mode = 'tool'; tool = 'outline'; file = "$portal/api/pitstop/file?id=12" })
    Check 'a page cropped into its bleed is refused, and says why' "$($sent[-1]) $($said -match 'lose its bleed')" '12:error:dd44:False True'
  }
  if ($Ghostscript -and $Pdf) {
    $out = Join-Path $tmp 'outlined.pdf'
    $settings = @('-dNoOutputFonts', '-dColorConversionStrategy=/LeaveColorUnchanged')
    Check 'type is turned into outlines' (Invoke-GsPdf $Pdf $out $settings $tmp -OwnFonts) ''
    Check 'and no font is left' ([Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($out)) -match '/FontDescriptor') $false
    if ($NoFontPdf) { Check 'a file missing a font is refused' ((Invoke-GsPdf $NoFontPdf $out $settings $tmp -OwnFonts) -like 'font:*') $true }
    foreach ($t in @('outline', $Pdf), @('small', $Pdf)) {
      $client | Add-Member -Force ScriptMethod GetByteArrayAsync { param($u) [Threading.Tasks.Task[byte[]]]::FromResult([IO.File]::ReadAllBytes($script:src)) }
      $script:src = $t[1]
      Invoke-Job ([pscustomobject]@{ id = '11'; claim = 'cc33'; name = 'c.pdf'; mode = 'tool'; tool = $t[0]; file = "$portal/api/pitstop/file?id=11" })
      Check "the $($t[0]) tool sends a new file" "$($sent[-1])" '11:ok:cc33:True'
    }
  }
} finally { [IO.Directory]::Delete($tmp, $true) }
'All checks passed.'
