[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)] [string]$TargetsJson,
  [Parameter(Mandatory=$false)] [string]$OutDir = ".\reports"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$cfg = Get-Content $TargetsJson -Raw | ConvertFrom-Json
$cred = Get-Credential -Message "Credenciales admin (lab) para WinRM HTTPS"
$sopt = New-PSSessionOption -SkipCACheck -SkipCNCheck

$rows = foreach ($t in $cfg.Targets) {
  Invoke-Command -ComputerName $t.ComputerName -UseSSL -Credential $cred -SessionOption $sopt -ScriptBlock {
    $start = Get-Date

    $hotfix = Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 1

    # Pending updates count (scan only)
    $session = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    $result = $searcher.Search("IsInstalled=0 and Type='Software'")
    $pending = $result.Updates.Count

    $rebootReq = Test-Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired"

    $end = Get-Date
    [pscustomobject]@{
      machine = $env:COMPUTERNAME
      lastHotfixId = $hotfix.HotFixID
      lastPatchDate = $hotfix.InstalledOn
      pendingUpdatesCount = $pending
      rebootRequired = $rebootReq
      start_time = $start.ToString("o")
      end_time = $end.ToString("o")
    }
  }
}

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$rows | ConvertTo-Json -Depth 6 | Out-File (Join-Path $OutDir "patch-status-$stamp.json") -Encoding UTF8
$rows | Export-Csv (Join-Path $OutDir "patch-status-$stamp.csv") -NoTypeInformation -Encoding UTF8
Write-Host "OK: Patch status saved (timestamp $stamp)"
