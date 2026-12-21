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
# It commits on the current branch and never pushes. Set GITHUB_TOKEN first for
# GitHub's higher rate limit.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$index = Join-Path $root 'data/index.json'

function Get-ItemCount { return (Get-Content -Raw -Encoding UTF8 $index | ConvertFrom-Json).counts.items }

# sync.ps1 and build-index.ps1 end with exit, so each runs in a process of its own.
function Invoke-Script([string]$Name) {
    & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $Name) | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "$Name exited with $LASTEXITCODE; nothing is committed" }
}

$before = Get-ItemCount

Invoke-Script 'sync.ps1'
$d = Get-Content -Raw -Encoding UTF8 (Join-Path $root 'data/trends.json') | ConvertFrom-Json
$d.sources | Select-Object id, status, count, kept, fetched, ms | Format-Table -AutoSize | Out-String | Write-Host
$bad = @($d.sources | Where-Object { $_.status -ne 'ok' })
Write-Host ("{0} items, {1} source(s) not ok" -f $d.counts.total, $bad.Count)

Invoke-Script 'build-index.ps1'

# A thin sync must not overwrite a good index with a worse one. The radar keeps
# every row it has ever seen, so the catalogue only grows; an index that shrank
# means the sync failed, not that the world did.
$after = Get-ItemCount
Write-Host ("index: {0} -> {1} items" -f $before, $after)
if ($after -lt $before) {
    Write-Host "the index shrank from $before to $after; nothing is committed. Put it back with: git checkout -- data/index.json data/ledger.json"
    exit 1
}

git -C $root diff --quiet HEAD -- data/index.json data/ledger.json
if ($LASTEXITCODE -eq 0) { Write-Host 'nothing changed'; exit 0 }
git -C $root commit --quiet -m "Refresh the published record ($after items)" -m "data/index.json is what the agent skill fetches." -- data/index.json data/ledger.json
if ($LASTEXITCODE -ne 0) { Write-Host 'the commit failed'; exit 1 }
Write-Host 'committed. Publish it with: git push'
exit 0
