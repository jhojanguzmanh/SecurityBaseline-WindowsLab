[CmdletBinding()]
param(
  [string]$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).ToString(),
  [string]$OutDir   = "",
  [string]$Label    = ""
)

$ErrorActionPreference = "Stop"

function Ensure-Dir([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path | Out-Null }
}

function Try-ReadJson([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  try { (Get-Content -LiteralPath $Path -Raw) | ConvertFrom-Json } catch { $null }
}

function As-Array($x) {
  if ($null -eq $x) { return @() }
  if ($x -is [System.Array]) { return $x }
  return @($x)
}

function Safe-Prop($obj, [string]$name) {
  if ($null -eq $obj) { return $null }
  $p = $obj.PSObject.Properties[$name]
  if ($null -eq $p) { return $null }
  return $p.Value
}

function Copy-Tree([string]$Source, [string]$DestRoot, [string]$Rel) {
  if (-not (Test-Path -LiteralPath $Source)) { return $false }
  $dest = Join-Path $DestRoot $Rel
  Ensure-Dir $dest
  Copy-Item -LiteralPath (Join-Path $Source "*") -Destination $dest -Recurse -Force
  return $true
}

# Defaults
if ([string]::IsNullOrWhiteSpace($OutDir)) {
  $OutDir = Join-Path $RepoRoot "releases"
}
Ensure-Dir $OutDir

$reportsLatest  = Join-Path $RepoRoot "reports\_latest"
$reportsHistory = Join-Path $RepoRoot "reports\_history"
$configDir      = Join-Path $RepoRoot "config"
$scriptsDir     = Join-Path $RepoRoot "scripts"
$dashDir        = Join-Path $RepoRoot "dashboards"
$evidenceDir    = Join-Path $RepoRoot "evidence"

$metaPath  = Join-Path $reportsLatest  "meta.json"
$runsPath  = Join-Path $reportsHistory "runs.json"
$patchPath = Join-Path $reportsLatest  "patch.json"
$compPath  = Join-Path $reportsLatest  "compliance.json"

$meta  = Try-ReadJson $metaPath
$runs  = Try-ReadJson $runsPath
$patch = Try-ReadJson $patchPath
$comp  = Try-ReadJson $compPath

$runId = [string](Safe-Prop $meta "runId")
if ([string]::IsNullOrWhiteSpace($runId)) { $runId = (Get-Date -Format "yyyyMMdd-HHmmss") }

$generatedAt = [string](Safe-Prop $meta "generatedAt")
if ([string]::IsNullOrWhiteSpace($generatedAt)) { $generatedAt = (Get-Date).ToString("o") }

# runs: puede ser array o objeto (intentamos varias formas sin asumir)
$runsArr = @()
if ($null -ne $runs) {
  if ($runs -is [System.Array]) { $runsArr = $runs }
  else {
    $maybeRuns = Safe-Prop $runs "runs"
    if ($maybeRuns) { $runsArr = As-Array $maybeRuns }
    else { $runsArr = As-Array $runs }
  }
}
$historyCount = (As-Array $runsArr).Length

# compliance stats (sin inventar: solo lo que hay)
$compArr = As-Array $comp
$ok   = ($compArr | Where-Object { $_.status -eq "OK" }).Length
$fail = ($compArr | Where-Object { $_.status -ne "OK" }).Length
$total = $compArr.Length
$machines = @($compArr | ForEach-Object { $_.machine } | Sort-Object -Unique)
$controls = @($compArr | ForEach-Object { $_.control } | Sort-Object -Unique)

# patch by machine
$patchArr = As-Array $patch
$patchByMachine = @()
foreach ($p in $patchArr) {
  $patchByMachine += [pscustomobject]@{
    machine             = $p.machine
    lastHotfixId        = $p.lastHotfixId
    lastPatchDate       = $p.lastPatchDate
    pendingUpdatesCount = $p.pendingUpdatesCount
    rebootRequired      = $p.rebootRequired
    start_time          = $p.start_time
    end_time            = $p.end_time
    PSComputerName      = $p.PSComputerName
  }
}

# Stage
$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$stage = Join-Path $env:TEMP ("SecurityBaseline-evidence-stage-" + $stamp)
if (Test-Path -LiteralPath $stage) { Remove-Item -Recurse -Force -LiteralPath $stage }
Ensure-Dir $stage

# Collect (pro)
$included = @()
if (Copy-Tree $configDir $stage "config")             { $included += "config" }
if (Copy-Tree $scriptsDir $stage "scripts")           { $included += "scripts" }
if (Copy-Tree $reportsLatest $stage "reports\_latest") { $included += "reports/_latest" }
if (Copy-Tree $reportsHistory $stage "reports\_history"){ $included += "reports/_history" }
if (Copy-Tree $dashDir $stage "dashboards")           { $included += "dashboards" }
if (Copy-Tree $evidenceDir $stage "evidence")         { $included += "evidence" }

# File list + checksums
$files = Get-ChildItem -Path $stage -Recurse -File
$items = @()
foreach ($f in $files) {
  $rel = $f.FullName.Substring($stage.Length).TrimStart("\") -replace "\\","/"
  $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
  $items += [pscustomobject]@{ path=$rel; sha256=$hash; bytes=$f.Length }
}

$checksumsPath = Join-Path $stage "checksums.sha256"
$items | Sort-Object path | ForEach-Object { "{0} *{1}" -f $_.sha256, ($_.path -replace "/","\") } |
  Set-Content -LiteralPath $checksumsPath -Encoding ascii

$manifest = [pscustomobject]@{
  project      = "Security Baseline & Patch Compliance (Windows Lab)"
  runId        = $runId
  generatedAt  = $generatedAt
  createdAt    = (Get-Date).ToString("o")
  included     = $included
  historyCount = $historyCount

  latestMeta       = $meta
  complianceStats  = [pscustomobject]@{ ok=$ok; fail=$fail; total=$total; machines=$machines; controls=$controls }
  patchByMachine   = $patchByMachine

  notes = @(
    "Lab-only: WinRM over HTTPS 5986; self-signed puede requerir SkipCACheck/SkipCNCheck/SkipRevocationCheck en el host.",
    "TrustedHosts limitado a IPs del lab (sin '*')."
  )

  files = $items
}

$manifestPath = Join-Path $stage "manifest.json"
$manifest | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $manifestPath -Encoding utf8

# Zip name
$runIdSafe = ($runId -replace '[^A-Za-z0-9_\-]+','_').Trim('_')
$labelSafe = ($Label -replace '[^A-Za-z0-9_\-]+','_').Trim('_')

$zipName = if ([string]::IsNullOrWhiteSpace($labelSafe)) {
  "SecurityBaseline-evidence-$runIdSafe.zip"
} else {
  "SecurityBaseline-evidence-$runIdSafe-$labelSafe.zip"
}

$zipPath = Join-Path $OutDir $zipName
if (Test-Path -LiteralPath $zipPath) { Remove-Item -Force -LiteralPath $zipPath }

Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $zipPath -Force

Write-Host "OK: Evidence pack created -> $zipPath" -ForegroundColor Green
Write-Host "OK: manifest.json + checksums.sha256 inside the zip" -ForegroundColor DarkGray
