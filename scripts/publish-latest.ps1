[CmdletBinding()]
param(
  [string]$ReportsDir = ".\reports",
  [string]$LatestDir  = ".\reports\_latest",
  [string]$HistoryDir = ".\reports\_history",
  [int]$MaxHistory    = 50
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Ensure-Dir([string]$Path) {
  New-Item -ItemType Directory -Path $Path -Force | Out-Null
}

function To-Int([object]$v) {
  if ($null -eq $v) { return 0 }
  if ($v -is [System.Array]) {
    $sum = 0
    foreach ($x in $v) { $sum += (To-Int $x) }
    return $sum
  }
  try { return [int]$v } catch {}
  try { return [Convert]::ToInt32($v) } catch {}
  return 0
}

function To-Bool([object]$v) {
  if ($null -eq $v) { return $false }
  if ($v -is [bool]) { return $v }
  $s = ($v.ToString()).Trim().ToLower()
  return ($s -eq "true" -or $s -eq "1" -or $s -eq "yes" -or $s -eq "y")
}

function Try-Date([object]$v) {
  if ($null -eq $v) { return $null }
  $candidates = @()
  if ($v -is [System.Array]) { $candidates = @($v) } else { $candidates = @($v) }

  foreach ($cd in $candidates) {
    if ($null -eq $cd) { continue }
    try { return [datetime]$cd } catch {}
  }
  return $null
}

$MaxHistory = To-Int $MaxHistory
if ($MaxHistory -lt 1) { $MaxHistory = 50 }

Ensure-Dir $LatestDir
Ensure-Dir $HistoryDir

# -------------------------
# 1) Publish compliance -> _latest
# -------------------------
$lastCsv  = Get-ChildItem $ReportsDir -Filter "compliance-*.csv"  -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
$lastJson = Get-ChildItem $ReportsDir -Filter "compliance-*.json" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1

if (-not $lastCsv -or -not $lastJson) {
  throw "No encuentro compliance-*.csv/json en '$ReportsDir'. Ejecuta primero verify-compliance.ps1."
}

Copy-Item $lastCsv.FullName  (Join-Path $LatestDir "compliance.csv")  -Force
Copy-Item $lastJson.FullName (Join-Path $LatestDir "compliance.json") -Force

$runId = $null
if ($lastCsv.Name -match '^compliance-(\d{8}-\d{6})\.csv$') { $runId = $Matches[1] }
if (-not $runId) { $runId = (Get-Date -Format "yyyyMMdd-HHmmss") }

# -------------------------
# 2) Publish patch -> _latest (si existe) o placeholder
# -------------------------
$lastPatchCsv  = Get-ChildItem $ReportsDir -Filter "patch-status-*.csv"  -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
$lastPatchJson = Get-ChildItem $ReportsDir -Filter "patch-status-*.json" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1

$patchCsvLatest  = Join-Path $LatestDir "patch.csv"
$patchJsonLatest = Join-Path $LatestDir "patch.json"

if ($lastPatchCsv -and $lastPatchJson) {
  Copy-Item $lastPatchCsv.FullName  $patchCsvLatest  -Force
  Copy-Item $lastPatchJson.FullName $patchJsonLatest -Force
} else {
  "machine,lastHotfixId,lastPatchDate,pendingUpdatesCount,rebootRequired,start_time,end_time" |
    Out-File $patchCsvLatest -Encoding utf8 -Force
  "[]" | Out-File $patchJsonLatest -Encoding utf8 -Force
}

# -------------------------
# 3) Build compliance summary
# -------------------------
$compRows = @(Import-Csv (Join-Path $LatestDir "compliance.csv"))
$total = $compRows.Count
$ok    = (@($compRows | Where-Object { $_.status -eq "OK" })).Count
$fail  = $total - $ok
$pct   = if ($total -gt 0) { [math]::Round(($ok / $total) * 100, 2) } else { 0 }

$machines = @($compRows | ForEach-Object { $_.machine } | Where-Object { $_ } | Select-Object -Unique | Sort-Object)
$controls = @($compRows | ForEach-Object { $_.control } | Where-Object { $_ } | Select-Object -Unique | Sort-Object)

$byMachine = @()
foreach ($m in $machines) {
  $mRows  = @($compRows | Where-Object { $_.machine -eq $m })
  $mTotal = $mRows.Count
  $mOk    = (@($mRows | Where-Object { $_.status -eq "OK" })).Count
  $byMachine += [pscustomobject]@{
    machine = $m
    ok      = $mOk
    fail    = ($mTotal - $mOk)
    total   = $mTotal
    pct     = if ($mTotal -gt 0) { [math]::Round(($mOk / $mTotal) * 100, 2) } else { 0 }
  }
}

# -------------------------
# 4) Patch summary robusto
# -------------------------
$patchRows = @()
try {
  $raw = Get-Content $patchJsonLatest -Raw
  $parsed = $raw | ConvertFrom-Json
  if ($parsed -is [System.Array]) { $patchRows = @($parsed) }
  elseif ($null -ne $parsed) { $patchRows = @($parsed) }
  else { $patchRows = @() }
} catch { $patchRows = @() }

$rebootCount  = 0
$pendingTotal = 0
$maxAgeDays   = $null

foreach ($p in $patchRows) {
  if (To-Bool $p.rebootRequired) { $rebootCount++ }
  $pendingTotal += (To-Int $p.pendingUpdatesCount)

  $d = Try-Date $p.lastPatchDate
  if ($d) {
    $age = [math]::Floor((New-TimeSpan -Start $d -End (Get-Date)).TotalDays)
    if ($null -eq $maxAgeDays) { $maxAgeDays = $age } else { $maxAgeDays = [math]::Max($maxAgeDays, $age) }
  }
}

$historyEntry = [pscustomobject]@{
  runId       = $runId
  generatedAt = (Get-Date).ToString("o")
  compliance  = [pscustomobject]@{
    pct      = $pct
    ok       = $ok
    fail     = $fail
    total    = $total
    machines = @($machines).Count
    controls = @($controls).Count
  }
  byMachine = @($byMachine)
  patchSummary = [pscustomobject]@{
    rebootPendingMachines = $rebootCount
    pendingUpdatesTotal   = $pendingTotal
    maxPatchAgeDays       = $maxAgeDays
  }
  artifacts = [pscustomobject]@{
    complianceCsv = "reports/_latest/compliance.csv"
    complianceJson= "reports/_latest/compliance.json"
    patchCsv      = "reports/_latest/patch.csv"
    patchJson     = "reports/_latest/patch.json"
  }
}

# -------------------------
# 5) Update runs.json (FIX: siempre array)
# -------------------------
$historyFile = Join-Path $HistoryDir "runs.json"
$existing = @()
if (Test-Path $historyFile) {
  try { $existing = Get-Content $historyFile -Raw | ConvertFrom-Json } catch { $existing = @() }
}
$existing = @($existing)  # fuerza array aunque venga single object o null

$merged = @($existing | Where-Object { $_ -and $_.runId -ne $runId })
$merged = @($merged + $historyEntry)
$merged = @($merged | Sort-Object runId)  # <-- FIX CLAVE: fuerza array tras Sort-Object

if (@($merged).Count -gt $MaxHistory) {
  $merged = @($merged | Select-Object -Last $MaxHistory)  # <-- FIX: fuerza array
}

$merged | ConvertTo-Json -Depth 10 | Out-File $historyFile -Encoding utf8 -Force

# -------------------------
# 6) meta.json
# -------------------------
$meta = [pscustomobject]@{
  runId       = $runId
  generatedAt = (Get-Date).ToString("o")
  sourceFiles = [pscustomobject]@{
    complianceCsv = $lastCsv.Name
    complianceJson= $lastJson.Name
    patchCsv      = if ($lastPatchCsv) { $lastPatchCsv.Name } else { "(placeholder)" }
    patchJson     = if ($lastPatchJson){ $lastPatchJson.Name } else { "(placeholder)" }
  }
  summary = [pscustomobject]@{
    compliancePct = $pct
    ok            = $ok
    fail          = $fail
    total         = $total
    machines      = $machines
    controlsCount = @($controls).Count
    patch         = $historyEntry.patchSummary
  }
}

$meta | ConvertTo-Json -Depth 10 | Out-File (Join-Path $LatestDir "meta.json") -Encoding utf8 -Force

Write-Host "OK: Latest published -> $LatestDir"
Write-Host ("OK: History updated  -> {0} (runs={1})" -f $historyFile, @($merged).Count)
Write-Host "CSV:  $($lastCsv.Name)"
Write-Host "JSON: $($lastJson.Name)"
if ($lastPatchCsv) { Write-Host "PATCH: $($lastPatchCsv.Name)" } else { Write-Host "PATCH: (no encontrado) -> placeholder creado en _latest" }

[pscustomobject]@{
  latestDir   = (Resolve-Path $LatestDir).Path
  historyFile = (Resolve-Path $historyFile).Path
  runId       = $runId
  compliance  = $meta.summary
}
