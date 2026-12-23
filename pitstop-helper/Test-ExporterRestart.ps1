# Checks Restore-Exporter's rules with stand-ins for the clock and the task, so nothing on the machine changes.
# Run: powershell -ExecutionPolicy Bypass -File pitstop-helper\Test-ExporterRestart.ps1
$ErrorActionPreference = 'Stop'
$errs = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'PitStopHelper.ps1'), [ref]$null, [ref]$errs)
if ($errs) { throw "FAIL: the helper doesn't parse: $($errs[0].Message)" }
Invoke-Expression $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq 'Restore-Exporter' }, $true)[0].Extent.Text

function Get-Date { $script:clock }
function Test-ExporterAlive { $script:alive }
function Get-ScheduledTask { [pscustomobject]@{ State = $script:state } }
function Get-ScheduledTaskInfo { [pscustomobject]@{ LastTaskResult = 1 } }
function Stop-ScheduledTask { $script:did += 'stop'; $script:state = 'Ready' }
function Start-ScheduledTask { $script:did += 'start'; if ($script:startWorks) { $script:state = 'Running' } }
function Start-Sleep { }
function Write-Log($m) { $script:log += $m }
function Reset($state) {
  $script:clock = [datetime]'2026-01-01'; $script:alive = $false; $script:state = $state; $script:startWorks = $false
  $script:did = @(); $script:log = @()
  $script:exporterQuiet = $null; $script:exporterTries = 0; $script:exporterNextTry = [datetime]::MinValue
}
# Polls once a minute and returns the minutes at which the task was started.
function Run($minutes) {
  $at = @()
  foreach ($m in 1..$minutes) {
    $n = @($script:did -eq 'start').Count
    Restore-Exporter
    if (@($script:did -eq 'start').Count -gt $n) { $at += $m - 1 }
    $script:clock = $script:clock.AddMinutes(1)
  }
  $at -join ','
}
function Check($what, $got, $want) { if ("$got" -ne "$want") { throw "FAIL: $what - got '$got', want '$want'" }; "ok: $what" }

Reset 'Ready'; $alive = $true
Check 'an exporter that answers is left alone' (Run 60) ''
Reset 'Ready'
Check 'a stopped one is started after 5 minutes, then 10, 20, 40, 60, 60 apart' (Run 200) '5,15,35,75,135,195'
Check 'a stopped one is never stopped first' ($did -contains 'stop') $false
Reset 'Running'
Check 'one that says Running gets 20 minutes' (Run 20) ''
Check 'and is then stopped and started' "$(Run 1) $($did -join ',')" '0 stop,start'
Reset 'Disabled'
Check 'a disabled task is left alone' (Run 120) ''
Reset 'Ready'; $startWorks = $true
$null = Run 6; $alive = $true; $null = Run 1
Check 'coming back clears the tries' "$exporterTries $($log[-1])" '0 InDesign exporter is answering again'
$alive = $false; $state = 'Ready'
Check 'a later stop starts over at 5 minutes' (Run 6) '5'
