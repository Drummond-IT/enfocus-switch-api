# Checks the helper's TIFF-to-PDF writer without PitStop or WIC (F-2306): three pages (CMYK, RGB, gray) make a PDF,
# a page that claims a huge size is refused before any pixels are allocated, and the whole-file cap holds.
# Run: pwsh -File pitstop-helper/Test-ImagePdf.ps1  (any PowerShell 5.1 or 7)
$ErrorActionPreference='Stop'
$ast=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot "PitStopHelper.ps1"),[ref]$null,[ref]$null)
$src=$ast.Extent.Text
$i=$src.IndexOf("if (-not ('DrummondPdfZ'"); $j=$src.IndexOf("function ConvertTo-ImagePdf"); Invoke-Expression $src.Substring($i,$j-$i)
foreach($n in 'Write-ImagePdf','Test-ImageSize'){ $f=$ast.FindAll({$args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $n},$true)[0]; Invoke-Expression $f.Extent.Text }
$cfg=$null
$pages=@(
 @{W=300;H=200;DpiX=300;DpiY=300;Space='DeviceCMYK';N=4},
 @{W=50;H=40;DpiX=96;DpiY=96;Space='DeviceRGB';N=3},
 @{W=10;H=10;DpiX=0;DpiY=0;Space='DeviceGray';N=1})
$read={ param($i,$limit) $q=$pages[$i]; Test-ImageSize $q.W $q.H $q.N $limit; $b=New-Object byte[] ($q.W*$q.H*$q.N); if($q.N -eq 4){for($k=0;$k -lt $b.Length;$k+=4){$b[$k]=255}}; [pscustomobject]@{W=$q.W;H=$q.H;DpiX=$q.DpiX;DpiY=$q.DpiY;Space=$q.Space;Bytes=$b} }
$outPdf=Join-Path ([IO.Path]::GetTempPath()) "out2.pdf"
Write-ImagePdf 3 $read $outPdf
$pdfText=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($outPdf))
if (-not $pdfText.StartsWith('%PDF-') -or ([regex]::Matches($pdfText,'/Type\s*/Page[^s]')).Count -ne 3 -or $pdfText -notmatch '%%EOF\s*$') { throw "FAIL: the PDF is not a 3-page PDF" }
"normal ok"
$script:alloc=$false
$big={ param($i,$limit) Test-ImageSize 60000 60000 4 $limit; $script:alloc=$true }
try { Write-ImagePdf 1 $big (Join-Path ([IO.Path]::GetTempPath()) "big.pdf"); throw "FAIL: oversized page was not refused" } catch { "big refused: $($_.Exception.Message); allocated=$script:alloc"; if ($script:alloc) { throw "FAIL: pixels allocated before the cap check" } }
$cfg=[pscustomobject]@{tiffMaxPageMB=1;tiffMaxTotalMB=2}
$many={ param($i,$limit) Test-ImageSize 700 700 2 $limit; [pscustomobject]@{W=700;H=700;DpiX=72;DpiY=72;Space='DeviceGray';Bytes=(New-Object byte[] 490000)} }
# Council 12-13: the FAIL is raised outside the try, so this check can fail.
$capped=$false
try { Write-ImagePdf 10 $many (Join-Path ([IO.Path]::GetTempPath()) "many.pdf") } catch { $capped=$true; "total refused: $($_.Exception.Message)" }
if (-not $capped) { throw "FAIL: total cap was not enforced" }
