# tests/all.ps1 - every check of this repository, in one command, on your own
# machine. There is no CI service: run it before every push.
#
#   powershell -ExecutionPolicy Bypass -File tests/all.ps1
#   pwsh -File tests/all.ps1                      # Linux, macOS
#
# It runs every check even after one failed and prints a table. A check this
# machine cannot run says SKIP, which is not a pass. Nothing is read from the
# network and no source is synced; it starts radar.ps1 on a spare port for the
# browser harnesses and stops it again.
#
# Exits 0 when all passed, 1 when any failed, 2 when one was skipped.

[CmdletBinding()]
param([int]$Port = 8478)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$results = New-Object System.Collections.Generic.List[object]
$thisShell = (Get-Process -Id $PID).Path

# The table proves what is in this folder. Say which commit that is, and what is
# in the folder and not in it.
$uncommitted = @(git -C $root status --porcelain).Count
Write-Host ('checking {0}, {1} uncommitted file(s)' -f (git -C $root rev-parse --short HEAD), $uncommitted)

function Add-Result([string]$Name, [string]$Verdict) {
    $results.Add([pscustomobject]@{ Name = $Name; Verdict = $Verdict })
}

# A child process per check: a script that calls exit must not end this one.
# Its output goes to the host, so what the function returns is the code alone.
function Invoke-Script([string]$Shell, [string[]]$Arguments) {
    & $Shell -NoProfile -ExecutionPolicy Bypass -File @Arguments | Out-Host
    return $LASTEXITCODE
}

function Get-Verdict([bool]$Passed) { if ($Passed) { return 'pass' } return 'FAIL' }

# -- the static suite, in each PowerShell this machine has -------------------
$shells = @()
foreach ($name in 'powershell', 'pwsh') {
    $found = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { $shells += @{ Name = $name; Path = $found.Source } }
}
foreach ($shell in $shells) {
    Write-Host "--- static checks ($($shell.Name))"
    $code = Invoke-Script $shell.Path @((Join-Path $root 'tests/check.ps1'))
    Add-Result "static checks ($($shell.Name))" (Get-Verdict ($code -eq 0))
}
if (-not ($shells | Where-Object { $_.Name -eq 'pwsh' })) { Add-Result 'static checks (pwsh: not installed here)' 'SKIP' }

# -- PSScriptAnalyzer, errors only -------------------------------------------
Write-Host '--- PSScriptAnalyzer'
if (Get-Module -ListAvailable PSScriptAnalyzer) {
    Import-Module PSScriptAnalyzer
    $found = @(Invoke-ScriptAnalyzer -Path $root -Recurse -Severity Error)
    if ($found.Count) { $found | Format-Table -AutoSize | Out-String | Write-Host }
    Add-Result 'PSScriptAnalyzer: no errors' (Get-Verdict ($found.Count -eq 0))
}
else { Add-Result 'PSScriptAnalyzer (Install-Module PSScriptAnalyzer -Scope CurrentUser)' 'SKIP' }

# -- the browser harnesses, against a radar of this checkout ------------------
Write-Host '--- browser harness'
$passed = $false
function Test-Serving {
    try { Invoke-WebRequest "http://localhost:$Port/api/status" -UseBasicParsing -TimeoutSec 2 | Out-Null; return $true } catch { return $false }
}
# A radar of another folder on this port would answer for this one.
$taken = Test-Serving
if ($taken) { Write-Host "something already answers on port $Port; stop it or pass -Port" }
else {
$server = Start-Process $thisShell -PassThru -WorkingDirectory $root -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f (Join-Path $root 'radar.ps1')),
    '-NoSync', '-NoOpen', '-Port', $Port)
try {
    $up = $false
    foreach ($i in 1..30) {
        if ($server.HasExited) { break }
        if (Test-Serving) { $up = $true; break }
        Start-Sleep -Milliseconds 700
    }
    if ($up -and -not $server.HasExited) { $passed = (Invoke-Script $thisShell @((Join-Path $root 'tests/run-harness.ps1'), '-Port', "$Port")) -eq 0 }
    else { Write-Host "radar.ps1 never started serving on port $Port" }
}
finally { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
}
Add-Result 'browser harness' (Get-Verdict $passed)

# -- the published demo still stages from the committed sample ----------------
Write-Host '--- demo site'
$site = Join-Path ([System.IO.Path]::GetTempPath()) ('jbelly-radar-site-' + [guid]::NewGuid().ToString('N'))
try {
    $code = Invoke-Script $thisShell @((Join-Path $root 'scripts/build-pages.ps1'), '-Sample', '-OutDir', $site)
    $problems = @()
    if ($code -ne 0) { $problems += 'build-pages.ps1 failed' }
    else {
        $page = Get-Content -Raw -Encoding UTF8 (Join-Path $site 'app/index.html')
        if ($page -notmatch 'window\.RADAR_STATIC = true') { $problems += 'the static flag did not land' }
        if ($page -notmatch 'Beta') { $problems += 'the beta notice did not land' }
        if (Test-Path (Join-Path $site 'app/ops')) { $problems += 'the operator console must not ship' }
        $size = (Get-Item (Join-Path $site 'data/trends.js')).Length
        if ($size -lt 100000) { $problems += "trends.js is only $size bytes" }
    }
    foreach ($p in $problems) { Write-Host "    $p" }
    Add-Result 'the demo site stages from the sample' (Get-Verdict ($problems.Count -eq 0))
}
finally { if (Test-Path $site) { Remove-Item -Recurse -Force $site } }

Write-Host ''
foreach ($r in $results) { Write-Host ('{0}  {1}' -f $r.Verdict, $r.Name) }
if ($uncommitted) { Write-Host "note: $uncommitted file(s) here are not in the commit" }
$verdicts = @($results | ForEach-Object { $_.Verdict })
if ($verdicts -contains 'FAIL') { exit 1 }
if ($verdicts -contains 'SKIP') { exit 2 }
exit 0
