# Compares the CMYK that PitStop makes with U.S. Web Coated (SWOP) v2, the setting in most of our Switch flows, and
# with the house profile, GRACoL 2013 CRPC6 (D1350, OI-1880). Every PDF in -From is copied to its own folder under
# -Work and converted twice with the lists the "Our press CMYK" tool runs. Ghostscript then reads the ink on both
# results, and the difference goes to results.csv.
# It never writes to -From, the helper, its config.json, or any Switch flow or PitStop setting. Needs no admin rights.
# Run on switch03: powershell -NoProfile -ExecutionPolicy Bypass -File Compare-CmykSource.ps1 -From <folder of PDFs> -Work <new folder>
# Undo: delete the -Work folder.
param(
  [Parameter(Mandatory = $true)][string]$From,
  [Parameter(Mandatory = $true)][string]$Work,
  [int]$Max = 20,
  [int]$Pages = 4,
  [string]$PitStop = 'C:\Program Files\Enfocus\Enfocus PitStop Server 26',
  [string]$Ghostscript,
  [string]$Swop = "$env:SystemRoot\System32\spool\drivers\color\USWebCoatedSWOP.icc",
  [string]$House,
  [int]$Minutes = 10
)
$ErrorActionPreference = 'Stop'
$cli = Join-Path $PitStop 'PitStopServerCLI.exe'
if (-not $House) { $House = Join-Path $PitStop 'Resources\ICC\IDEAlliance\GRACoL2013_CRPC6.icc' }
if (-not $Ghostscript) {
  $Ghostscript = Get-ChildItem "$env:ProgramFiles\gs\*\bin\gswin64c.exe" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1 -ExpandProperty FullName
}
$srgb = "$env:SystemRoot\System32\spool\drivers\color\sRGB Color Space Profile.icm"
$lists = @('Convert all RGB to CMYK', 'If it looks Black and convert to Black') | ForEach-Object { Join-Path $PitStop "Resources\Action Lists\Color\$_.eal" }
foreach ($p in @($From, $cli, $Ghostscript, $Swop, $House, $srgb) + $lists) {
  if (-not $p -or -not (Test-Path -LiteralPath $p)) { throw "Not found: $p" }
}
if (Test-Path -LiteralPath $Work) { throw "$Work already exists. Name a new folder." }
$fromFull = (Resolve-Path -LiteralPath $From).ProviderPath.TrimEnd('\')
$workFull = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Work).TrimEnd('\')
if ("$workFull\".StartsWith("$fromFull\", [StringComparison]::OrdinalIgnoreCase)) { throw 'The work folder must be outside the source folder.' }
[void][IO.Directory]::CreateDirectory($workFull)

function Esc([string]$s) { [Security.SecurityElement]::Escape($s) }

function Invoke-Tool([string]$exe, [string[]]$argList, [string]$log) {
  $p = Start-Process -FilePath $exe -ArgumentList $argList -PassThru -NoNewWindow -RedirectStandardError "$log.err.txt" -RedirectStandardOutput "$log.out.txt"
  $null = $p.Handle   # keeps ExitCode readable after the process ends
  if (-not $p.WaitForExit($Minutes * 60000)) { & taskkill.exe /T /F /PID $p.Id 2>&1 | Out-Null; return -999 }
  $p.WaitForExit()
  return $p.ExitCode
}

# The same color management as the helper's Get-HouseCmXml, with the CMYK profile passed in.
function Convert-Pdf([string]$in, [string]$out, [string]$icc, [string]$dir, [string]$name) {
  $one = { param($intent) "<cf:Enabled>true</cf:Enabled><cf:RenderingIntent>$intent</cf:RenderingIntent><cf:SourceICCProfiles><cf:RGB>$(Esc $srgb)</cf:RGB><cf:CMYK>$(Esc $icc)</cf:CMYK></cf:SourceICCProfiles><cf:TargetICCProfiles><cf:RGB>$(Esc $srgb)</cf:RGB><cf:CMYK>$(Esc $icc)</cf:CMYK></cf:TargetICCProfiles>" }
  $m = ($lists | ForEach-Object { "<cf:ActionList>$(Esc $_)</cf:ActionList>" }) -join ''
  $xml = @"
<?xml version="1.0" encoding="utf-8"?>
<cf:Configuration xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:cf="http://www.enfocus.com/PitStop/25.03/PitStopServerCLI_Configuration.xsd">
  <cf:Versioning><cf:Version>15</cf:Version><cf:VersioningStrategy>BestEffort</cf:VersioningStrategy></cf:Versioning>
  <cf:Initialize><cf:ProcessingMethod>EnforceInternal</cf:ProcessingMethod></cf:Initialize>
  <cf:TaskReport><cf:TaskReportPath>$(Esc (Join-Path $dir "$name-task.xml"))</cf:TaskReportPath></cf:TaskReport>
  <cf:Process>
    <cf:InputPDF><cf:InputPath>$(Esc $in)</cf:InputPath></cf:InputPDF>
    <cf:OutputPDF><cf:OutputPath>$(Esc $out)</cf:OutputPath></cf:OutputPDF>
    <cf:Reports><cf:ReportJSON><cf:ReportPath>$(Esc (Join-Path $dir "$name-report.json"))</cf:ReportPath></cf:ReportJSON></cf:Reports>
    <cf:Mutators>$m</cf:Mutators>
    <cf:ColorManagement><cf:Images>$(& $one 'Perceptual')</cf:Images><cf:OtherObjects>$(& $one 'Relative')</cf:OtherObjects><cf:UseBlackPointCompensation>true</cf:UseBlackPointCompensation></cf:ColorManagement>
  </cf:Process>
</cf:Configuration>
"@
  $cfgFile = Join-Path $dir "$name-config.xml"
  [IO.File]::WriteAllText($cfgFile, $xml, (New-Object Text.UTF8Encoding $false))
  $code = Invoke-Tool $cli @('-config', "`"$cfgFile`"") (Join-Path $dir "$name-pitstop")
  if ($code -ne 0) { throw "PitStop ended with $code on the $name copy" }
  if (-not (Test-Path -LiteralPath $out)) { throw "PitStop wrote no $name file" }
}

# One CMYK picture per page at 36 dpi. dUseFastColor reads the ink numbers as they are, whatever profile is attached.
function Get-InkPages([string]$pdf, [string]$dir, [string]$name) {
  $a = @('-dSAFER', '-dBATCH', '-dNOPAUSE', '-dQUIET', '-sDEVICE=tiff32nc', '-dUseFastColor=true', '-r36', '-dFirstPage=1', "-dLastPage=$Pages", "-sOutputFile=`"$(Join-Path $dir "$name-%03d.tif")`"", "`"$pdf`"")
  $code = Invoke-Tool $Ghostscript $a (Join-Path $dir "$name-gs")
  if ($code -ne 0) { throw "Ghostscript ended with $code on the $name copy" }
  @(Get-ChildItem -LiteralPath $dir -File -Filter "$name-*.tif" | Sort-Object Name)
}

Add-Type -AssemblyName PresentationCore, WindowsBase
function Read-Ink([string]$path) {
  $fs = [IO.File]::OpenRead($path)
  try {
    $dec = New-Object System.Windows.Media.Imaging.TiffBitmapDecoder($fs, [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat, [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
    $f = $dec.Frames[0]
    if ($f.Format -ne [System.Windows.Media.PixelFormats]::Cmyk32) { throw "$path is not CMYK" }
    $buf = New-Object 'byte[]' ($f.PixelWidth * 4 * $f.PixelHeight)
    $f.CopyPixels($buf, $f.PixelWidth * 4, 0)
    , $buf
  } finally { $fs.Dispose() }
}

$rows = @()
$n = 0
foreach ($pdf in (Get-ChildItem -LiteralPath $From -File -Filter '*.pdf' | Sort-Object LastWriteTime -Descending | Select-Object -First $Max)) {
  $n++
  $row = [ordered]@{ File = $pdf.Name; Pages = 0; ChangedPct = $null; MeanInkDiff = $null; P99InkDiff = $null; MaxInkSwop = $null; MaxInkHouse = $null; Problem = '' }
  try {
    $dir = Join-Path $workFull ('{0:d2}' -f $n)
    [void][IO.Directory]::CreateDirectory($dir)
    $in = Join-Path $dir 'input.pdf'
    Copy-Item -LiteralPath $pdf.FullName -Destination $in
    Convert-Pdf $in (Join-Path $dir 'swop.pdf') $Swop $dir 'swop'
    Convert-Pdf $in (Join-Path $dir 'house.pdf') $House $dir 'house'
    $s = @(Get-InkPages (Join-Path $dir 'swop.pdf') $dir 'swop')
    $h = @(Get-InkPages (Join-Path $dir 'house.pdf') $dir 'house')
    if (-not $s.Count -or $s.Count -ne $h.Count) { throw 'The two copies have different page counts' }
    # Per pixel: the largest difference among the four inks, 0 to 255. Paper left blank in both copies isn't counted.
    $hist = New-Object 'long[]' 256
    $count = 0; $sum = 0; $maxS = 0; $maxH = 0
    for ($p = 0; $p -lt $s.Count; $p++) {
      $a = Read-Ink $s[$p].FullName; $b = Read-Ink $h[$p].FullName
      if ($a.Length -ne $b.Length) { throw 'The two copies have different page sizes' }
      for ($i = 0; $i -lt $a.Length; $i += 4) {
        $ta = $a[$i] + $a[$i + 1] + $a[$i + 2] + $a[$i + 3]
        $tb = $b[$i] + $b[$i + 1] + $b[$i + 2] + $b[$i + 3]
        if (-not ($ta + $tb)) { continue }
        $d = 0
        for ($c = 0; $c -lt 4; $c++) { $x = [Math]::Abs($a[$i + $c] - $b[$i + $c]); if ($x -gt $d) { $d = $x } }
        $hist[$d]++; $count++; $sum += $d
        if ($ta -gt $maxS) { $maxS = $ta }; if ($tb -gt $maxH) { $maxH = $tb }
      }
    }
    $row.Pages = $s.Count
    if ($count) {
      $left = [Math]::Floor($count * 0.01); $p99 = 0
      for ($v = 255; $v -ge 0; $v--) { $left -= $hist[$v]; if ($left -lt 0) { $p99 = $v; break } }
      # Under 2% ink is rounding, not a change.
      $same = 0; for ($v = 0; $v -le 5; $v++) { $same += $hist[$v] }
      $row.ChangedPct = [Math]::Round(100 * ($count - $same) / $count, 1)
      $row.MeanInkDiff = [Math]::Round($sum / $count * 100 / 255, 1)
      $row.P99InkDiff = [Math]::Round($p99 * 100 / 255, 1)
      $row.MaxInkSwop = [Math]::Round($maxS * 100 / 255)
      $row.MaxInkHouse = [Math]::Round($maxH * 100 / 255)
    } else { $row.Problem = 'No ink on the pages read' }
  } catch { $row.Problem = $_.Exception.Message }
  $rows += [pscustomobject]$row
}
if (-not $rows.Count) { throw "No PDFs in $From" }
$rows | Export-Csv -LiteralPath (Join-Path $workFull 'results.csv') -NoTypeInformation -Encoding UTF8
$rows | Format-Table -AutoSize
