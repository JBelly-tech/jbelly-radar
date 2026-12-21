# scripts/refresh-record.ps1 - refresh the published record: sync the sources,
# report their health, rebuild data/index.json and commit it with the ledger.
#
#   powershell -ExecutionPolicy Bypass -File scripts/refresh-record.ps1
#
# Run it by hand, about once a week. The agent skill in skills/ fetches
# data/index.json from this repository, so the record is as fresh as the last
# run that was pushed. It reads 54 servers that belong to other people: once a
# week is enough to notice a source that has gone quiet.
#
# It commits on the current branch and never pushes; an agent runs it on a branch,
# never on main. Set GITHUB_TOKEN first for GitHub's higher rate limit.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$indexPath = 'data/index.json'
$ledgerPath = 'data/ledger.json'

function Read-Now([string]$Path) { return [System.IO.File]::ReadAllText((Join-Path $root $Path), [System.Text.Encoding]::UTF8) }

# What this run is judged against is the COMMITTED record, never the working
# files: a run that failed leaves a thinner record there, and a second run would
# otherwise take that for the starting point and commit the loss.
function Read-Committed([string]$Path) {
    $encoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
        $text = (git -C $root show "HEAD:$Path") -join "`n"
        if ($LASTEXITCODE -ne 0) { throw "git cannot read $Path at HEAD" }
        return $text
    }
    finally { [Console]::OutputEncoding = $encoding }
}

function Get-IndexCount([string]$Json) { return [int](ConvertFrom-Json $Json).counts.items }
function Get-LedgerKeys([string]$Json) { return @((ConvertFrom-Json $Json).PSObject.Properties | ForEach-Object { $_.Name }) }
# builtAt moves on every run, so on its own it is not a change.
function Remove-BuildDate([string]$Json) { return ($Json -replace '"builtAt":"[^"]*"', '').Trim() }

function Stop-Run([string]$Why) {
    Write-Host "$Why; nothing is committed. Put the record back with: git checkout -- $indexPath $ledgerPath"
    exit 1
}

# sync.ps1 and build-index.ps1 end with exit, so each runs in a process of its own.
function Invoke-Script([string]$Name) {
    & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $Name) | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Name exited with $LASTEXITCODE; nothing is committed" }
}

$oldIndex = Read-Committed $indexPath
$oldItems = Get-IndexCount $oldIndex
$oldRows = Get-LedgerKeys (Read-Committed $ledgerPath)

Invoke-Script 'sync.ps1'
$d = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'data/trends.json') | ConvertFrom-Json
$d.sources | Select-Object id, status, count, kept, fetched, ms | Format-Table -AutoSize | Out-String | Write-Host
$bad = @($d.sources | Where-Object { $_.status -ne 'ok' })
Write-Host ("{0} items, {1} source(s) not ok" -f $d.counts.total, $bad.Count)
# sync.ps1 ends well even when nothing answered: one dead feed must not cost the
# run. All of them dead is no refresh, and must not get today's date.
if ($bad.Count -eq @($d.sources).Count) { Stop-Run 'no source answered' }

Invoke-Script 'build-index.ps1'

# A thin sync must not overwrite a good index with a worse one. The radar keeps
# every row it has ever seen, so the index never shrinks and no row of the ledger
# goes away; either one means the sync failed, not that the world did. Rows are
# looked for by key: a count can hold while new rows hide lost ones.
$newIndex = Read-Now $indexPath
$items = Get-IndexCount $newIndex
$rows = Get-LedgerKeys (Read-Now $ledgerPath)
$kept = New-Object 'System.Collections.Generic.HashSet[string]' (, [string[]]$rows)
$lost = @($oldRows | Where-Object { -not $kept.Contains($_) }).Count
Write-Host ("index: {0} -> {1} items; ledger: {2} -> {3} rows" -f $oldItems, $items, $oldRows.Count, $rows.Count)
if ($items -lt $oldItems) { Stop-Run "the index shrank from $oldItems to $items" }
if ($lost) { Stop-Run "the ledger lost $lost row(s) it had" }

git -C $root diff --quiet HEAD -- $ledgerPath
if ($LASTEXITCODE -eq 0 -and (Remove-BuildDate $newIndex) -eq (Remove-BuildDate $oldIndex)) {
    git -C $root checkout --quiet -- $indexPath
    Write-Host 'nothing changed'
    exit 0
}
git -C $root commit --quiet -m "Refresh the published record ($items items)" -m "data/index.json is what the agent skill fetches." -- $indexPath $ledgerPath
if ($LASTEXITCODE -ne 0) { Write-Host 'the commit failed'; exit 1 }
Write-Host 'committed. Publish it with: git push'
exit 0
