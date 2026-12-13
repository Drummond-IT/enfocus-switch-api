# Checks the live helper's folder guard (D631 a) on Windows, in an elevated PowerShell: a folder made beforehand with
# ordinary inherited permissions, or with an extra entry, is not trusted and is moved aside; the new one is trusted.
# Run: powershell -ExecutionPolicy Bypass -File pitstop-helper\Test-LiveFolder.ps1
$ErrorActionPreference = 'Stop'
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'PitStopHelper.ps1'), [ref]$null, [ref]$null)
foreach ($n in 'Test-LiveFolder', 'New-LiveFolder') {
  $f = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $n }, $true)[0]
  Invoke-Expression $f.Extent.Text
}
$p = Join-Path $env:TEMP ('live-guard-' + [guid]::NewGuid())
New-Item -ItemType Directory $p | Out-Null   # made beforehand, inherited permissions, owned by whoever ran this
Set-Content (Join-Path $p 'planted.txt') 'x'
if (Test-LiveFolder $p) { throw 'FAIL: a folder made beforehand was trusted' }
New-LiveFolder $p | Out-Null
if (-not (Test-LiveFolder $p)) { throw 'FAIL: the new folder is not trusted' }
if (Test-Path (Join-Path $p 'planted.txt')) { throw 'FAIL: the planted file is still in the live folder' }
$a = Get-Acl $p
$a.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule 'Everyone', 'Read', 'Allow'))
Set-Acl $p $a
if (Test-LiveFolder $p) { throw 'FAIL: a folder with an extra entry was trusted' }
Get-ChildItem (Split-Path $p) -Directory -Filter ((Split-Path $p -Leaf) + '*') | Remove-Item -Recurse -Force
'ok: made-beforehand folder moved aside, new folder trusted, extra entry refused'
