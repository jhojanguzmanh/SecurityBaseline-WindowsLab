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

$results = foreach ($t in $cfg.Targets) {
  $cn = $t.ComputerName
  try {
    Invoke-Command -ComputerName $cn -UseSSL -Credential $cred -SessionOption $sopt -ScriptBlock {
      $os = Get-CimInstance Win32_OperatingSystem
      $cs = Get-CimInstance Win32_ComputerSystem
      $ips = (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
              Where-Object {$_.IPAddress -notlike "169.254.*" -and $_.IPAddress -ne "127.0.0.1"} |
              Select-Object -ExpandProperty IPAddress) -join ","

      [pscustomobject]@{
        Hostname   = $env:COMPUTERNAME
        Domain     = $cs.Domain
        OS         = $os.Caption
        Version    = $os.Version
        Build      = $os.BuildNumber
        LastBoot   = $os.LastBootUpTime
        IPs        = $ips
      }
    }
  } catch {
    [pscustomobject]@{
      Hostname="TBD"; Domain="TBD"; OS="TBD"; Version="TBD"; Build="TBD"; LastBoot=$null; IPs="TBD"
      Error=("Inventory failed for {0}: {1}" -f $cn, $_.Exception.Message)
    }
  }
}

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$results | ConvertTo-Json -Depth 6 | Out-File (Join-Path $OutDir "inventory-$stamp.json") -Encoding UTF8
$results | Export-Csv (Join-Path $OutDir "inventory-$stamp.csv") -NoTypeInformation -Encoding UTF8
Write-Host "OK: Inventory saved to $OutDir (timestamp $stamp)"
