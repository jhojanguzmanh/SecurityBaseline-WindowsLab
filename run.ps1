<#  run.ps1 - Orquestador one-shot (Security Baseline & Patch Compliance)

USO:
  powershell -ExecutionPolicy Bypass -File .\run.ps1 -RepoRoot "C:\Lab\SecurityBaseline" -ServeDashboard -OpenDashboard -Label linkedin

HACE:
  1) (Opcional) Test-NetConnection 5986
  2) verify-compliance.ps1
  3) patch-status.ps1
  4) publish-latest.ps1
  5) build-evidence-pack.ps1 (zip con manifest + checksums)
  6) ZIP final "SUBMIT" (un único archivo para subir)
  7) (Opcional) sirve y abre el dashboard
#>

[CmdletBinding()]
param(
  [string]$RepoRoot = "",

  [int]$Port = 8080,
  [switch]$ServeDashboard,
  [switch]$OpenDashboard,

  [string]$Label = "linkedin",

  [switch]$SkipConnectivityTest,
  [switch]$SkipEvidencePack,
  [switch]$SkipSubmitZip
)

$ErrorActionPreference = "Stop"

function Ensure-Dir([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path | Out-Null }
}

function Fail([string]$Msg) {
  Write-Host "ERROR: $Msg" -ForegroundColor Red
  exit 1
}

function Try-ReadJson([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  try {
    (Get-Content -LiteralPath $Path -Raw) | ConvertFrom-Json
  } catch {
    $null
  }
}

function Get-ScriptDir() {
  # Evita acceder a .Path directamente (StrictMode safe)
  try {
    $cmd = $MyInvocation.MyCommand
    if ($null -ne $cmd) {
      $defProp = $cmd.PSObject.Properties["Definition"]
      if ($defProp -and $defProp.Value) {
        $def = [string]$defProp.Value
        if (Test-Path -LiteralPath $def) { return (Split-Path -Parent $def) }
      }
    }
  } catch { }
  return (Get-Location).Path
}

function Get-TargetIps([string]$TargetsJsonPath) {
  $fallback = @("192.168.56.21","192.168.56.22")

  $t = Try-ReadJson $TargetsJsonPath
  if ($null -eq $t) { return $fallback }

  $ips = New-Object System.Collections.Generic.List[string]

  function AddIfIp($v) {
    if ($null -eq $v) { return }
    $s = [string]$v
    if ($s -match '^\d{1,3}(\.\d{1,3}){3}$') { $ips.Add($s) | Out-Null }
  }

  $candidates = @()
  if ($t -is [System.Array]) { $candidates += $t }
  elseif ($t.PSObject.Properties.Name -contains "targets") { $candidates += @($t.targets) }
  else { $candidates += $t }

  foreach ($obj in $candidates) {
    if ($null -eq $obj) { continue }
    foreach ($k in @("ip","host","address","computerName","psComputerName","PSComputerName")) {
      if ($obj.PSObject.Properties.Name -contains $k) { AddIfIp $obj.$k }
    }
  }

  $unique = $ips | Select-Object -Unique
  if ($unique.Count -eq 0) { return $fallback }
  return $unique
}

# ---- Resolve RepoRoot ----
if ([string]::IsNullOrWhiteSpace($RepoRoot)) { $RepoRoot = Get-ScriptDir }
try {
  $RepoRoot = (Get-Item -LiteralPath $RepoRoot -ErrorAction Stop).FullName
} catch {
  try { $RepoRoot = [System.IO.Path]::GetFullPath($RepoRoot) } catch { }
}

# Paths
$ConfigDir   = Join-Path $RepoRoot "config"
$ScriptsDir  = Join-Path $RepoRoot "scripts"
$ReportsDir  = Join-Path $RepoRoot "reports"
$EvidenceDir = Join-Path $RepoRoot "evidence"
$ReleasesDir = Join-Path $RepoRoot "releases"

$TargetsJson  = Join-Path $ConfigDir "targets.json"
$BaselineJson = Join-Path $ConfigDir "baseline.json"

$VerifyScript  = Join-Path $ScriptsDir "verify-compliance.ps1"
$PatchScript   = Join-Path $ScriptsDir "patch-status.ps1"
$PublishScript = Join-Path $ScriptsDir "publish-latest.ps1"
$ServeScript   = Join-Path $ScriptsDir "serve-dashboard.ps1"
$BuildPack     = Join-Path $ScriptsDir "build-evidence-pack.ps1"

# Preflight
if (-not (Test-Path -LiteralPath $RepoRoot))      { Fail "RepoRoot no existe: $RepoRoot" }
if (-not (Test-Path -LiteralPath $TargetsJson))   { Fail "Falta config\targets.json: $TargetsJson" }
if (-not (Test-Path -LiteralPath $BaselineJson))  { Fail "Falta config\baseline.json: $BaselineJson" }
foreach ($p in @($VerifyScript,$PatchScript,$PublishScript)) {
  if (-not (Test-Path -LiteralPath $p)) { Fail "Falta script requerido: $p" }
}

Ensure-Dir $ReportsDir
Ensure-Dir $EvidenceDir
Ensure-Dir $ReleasesDir

# Transcript
$RunStamp = Get-Date -Format "yyyyMMdd-HHmmss"
$RunLogsDir = Join-Path $EvidenceDir "runlogs"
Ensure-Dir $RunLogsDir
$TranscriptPath = Join-Path $RunLogsDir ("run-" + $RunStamp + ".log")

Start-Transcript -Path $TranscriptPath -Force | Out-Null

try {
  Write-Host "== SecurityBaseline run.ps1 ==" -ForegroundColor Cyan
  Write-Host "RepoRoot: $RepoRoot"
  Write-Host "Time:     $(Get-Date -Format o)"
  Write-Host ""

  if (-not $SkipConnectivityTest) {
    Write-Host "== Connectivity (WinRM HTTPS 5986) ==" -ForegroundColor Cyan
    $ips = Get-TargetIps -TargetsJsonPath $TargetsJson
    foreach ($ip in $ips) {
      Write-Host "-- Test-NetConnection $ip:5986"
      Test-NetConnection $ip -Port 5986 | Select-Object ComputerName,RemotePort,TcpTestSucceeded | Format-Table -AutoSize
      Write-Host ""
    }
  }

  Write-Host "== 1) verify-compliance ==" -ForegroundColor Cyan
  & $VerifyScript -TargetsJson $TargetsJson -BaselineJson $BaselineJson -OutDir $ReportsDir

  Write-Host "== 2) patch-status ==" -ForegroundColor Cyan
  & $PatchScript -TargetsJson $TargetsJson -OutDir $ReportsDir

  Write-Host "== 3) publish-latest ==" -ForegroundColor Cyan
  & $PublishScript

  $LatestMetaPath = Join-Path $ReportsDir "_latest\meta.json"
  if (-not (Test-Path -LiteralPath $LatestMetaPath)) { Fail "No se generó reports\_latest\meta.json. Revisa publish-latest." }

  $meta = Try-ReadJson $LatestMetaPath
  $runId = $RunStamp
  if ($null -ne $meta -and $meta.PSObject.Properties.Name -contains "runId") {
    if (-not [string]::IsNullOrWhiteSpace([string]$meta.runId)) { $runId = [string]$meta.runId }
  }

  Write-Host "Latest runId: $runId" -ForegroundColor DarkGray

  $evidenceZip = $null
  if (-not $SkipEvidencePack) {
    if (-not (Test-Path -LiteralPath $BuildPack)) { Fail "No existe scripts\build-evidence-pack.ps1" }

    Write-Host "== 4) build-evidence-pack ==" -ForegroundColor Cyan
    & $BuildPack -Label $Label -Verbose

    $labelSafe = ($Label -replace '[^A-Za-z0-9_\-]+','_').Trim('_')
    $runIdSafe = ($runId -replace '[^A-Za-z0-9_\-]+','_').Trim('_')

    $evidenceZip = if ($labelSafe) {
      Join-Path $ReleasesDir ("SecurityBaseline-evidence-" + $runIdSafe + "-" + $labelSafe + ".zip")
    } else {
      Join-Path $ReleasesDir ("SecurityBaseline-evidence-" + $runIdSafe + ".zip")
    }

    if (-not (Test-Path -LiteralPath $evidenceZip)) { $evidenceZip = $null }
  }

  if (-not $SkipSubmitZip) {
    Write-Host "== 5) SUBMIT ZIP ==" -ForegroundColor Cyan

    $submitStage = Join-Path $env:TEMP ("SecurityBaseline-submit-stage-" + $RunStamp)
    if (Test-Path -LiteralPath $submitStage) { Remove-Item -Recurse -Force -LiteralPath $submitStage }
    Ensure-Dir $submitStage

    $pathsToInclude = @(
      (Join-Path $ReportsDir "_latest"),
      (Join-Path $ReportsDir "_history"),
      (Join-Path $ConfigDir "baseline.json"),
      (Join-Path $ConfigDir "targets.json"),
      (Join-Path $RepoRoot "run.ps1"),
      (Join-Path $EvidenceDir "runlogs")
    )

    foreach ($docName in @("README.md","CHECKLIST.md","DEMO_GUIDE.md","LINKEDIN.md")) {
      $p = Join-Path $RepoRoot $docName
      if (Test-Path -LiteralPath $p) { $pathsToInclude += $p }
    }

    $dashDir = Join-Path $RepoRoot "dashboards"
    if (Test-Path -LiteralPath $dashDir) { $pathsToInclude += $dashDir }

    if ($null -ne $evidenceZip) {
      Copy-Item -LiteralPath $evidenceZip -Destination (Join-Path $submitStage (Split-Path $evidenceZip -Leaf)) -Force
    }

    $envPath = Join-Path $submitStage "environment.txt"
    @(
      "Date: $(Get-Date -Format o)",
      "Computer: $env:COMPUTERNAME",
      "User: $env:USERNAME",
      "PSVersion: $($PSVersionTable.PSVersion)",
      "RepoRoot: $RepoRoot",
      "LatestMeta: $LatestMetaPath"
    ) | Set-Content -LiteralPath $envPath -Encoding utf8

    foreach ($p in $pathsToInclude) {
      if (-not (Test-Path -LiteralPath $p)) { continue }
      $name = Split-Path $p -Leaf
      $dest = Join-Path $submitStage $name
      Copy-Item -LiteralPath $p -Destination $dest -Recurse -Force
    }

    $runIdSafe2 = ($runId -replace '[^A-Za-z0-9_\-]+','_').Trim('_')
    $submitZip = Join-Path $ReleasesDir ("SecurityBaseline-SUBMIT-" + $runIdSafe2 + ".zip")
    if (Test-Path -LiteralPath $submitZip) { Remove-Item -Force -LiteralPath $submitZip }

    Compress-Archive -Path (Join-Path $submitStage "*") -DestinationPath $submitZip -Force

    Write-Host ""
    Write-Host "SUBMIT ZIP listo para subir:" -ForegroundColor Green
    Write-Host "  $submitZip"
  }

  if ($ServeDashboard) {
    if (Test-Path -LiteralPath $ServeScript) {
      Write-Host "== 6) Serve dashboard (nueva ventana) ==" -ForegroundColor Cyan
      Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoExit","-ExecutionPolicy","Bypass","-File",$ServeScript,"-Port",$Port) | Out-Null
    } else {
      Write-Warning "No existe $ServeScript. Omito ServeDashboard."
    }
  }

  if ($OpenDashboard) {
    $url = "http://localhost:$Port/index.html"
    Write-Host "Abriendo dashboard: $url" -ForegroundColor Cyan
    Start-Process $url | Out-Null
  }

  Write-Host ""
  Write-Host "DONE." -ForegroundColor Green
}
finally {
  Stop-Transcript | Out-Null
  Write-Host "Transcript: $TranscriptPath" -ForegroundColor DarkGray
}
