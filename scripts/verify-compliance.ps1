[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)] [string]$TargetsJson,
  [Parameter(Mandatory=$true)] [string]$BaselineJson,
  [Parameter(Mandatory=$false)] [string]$OutDir = ".\reports"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

$cfg  = Get-Content $TargetsJson -Raw | ConvertFrom-Json
$base = Get-Content $BaselineJson -Raw | ConvertFrom-Json

$baseLite = [pscustomobject]@{
  PasswordMinLength = [int]$base.Password.MinLength
  LockoutThreshold  = [int]$base.Lockout.Threshold
  SecurityMaxBytes  = [int64]$base.EventLogs.SecurityMaxBytes
}

$cred = Get-Credential -Message "Credenciales admin (lab) para WinRM HTTPS"
$sopt = New-PSSessionOption -SkipCACheck -SkipCNCheck -SkipRevocationCheck

$all = [System.Collections.Generic.List[object]]::new()

function Add-ResultRow {
  param(
    [string]$Machine,[string]$ComputerName,[string]$Control,[string]$Status,
    [string]$Expected,[string]$Observed,[string]$Evidence
  )
  $all.Add([pscustomobject]@{
    machine=$Machine; computerName=$ComputerName; control=$Control; status=$Status
    expected=$Expected; observed=$Observed; evidence=$Evidence
    timestamp=(Get-Date).ToString("o")
  }) | Out-Null
}

foreach ($t in $cfg.Targets) {
  $cn = $t.ComputerName
  Write-Host "`n== Verifying compliance on $($t.Name) ($cn) =="

  $sess = $null
  try {
    $sess = New-PSSession -ComputerName $cn -UseSSL -Port 5986 -Credential $cred -SessionOption $sopt -ErrorAction Stop

    $checks = Invoke-Command -Session $sess -ArgumentList $baseLite -ErrorAction Stop -ScriptBlock {
      param($Base)

      Set-StrictMode -Version Latest
      $ErrorActionPreference = "Stop"

      function New-Check($Control,$Expected,$Observed,$Status,$Evidence) {
        [pscustomobject]@{ control=$Control; expected=$Expected; observed=$Observed; status=$Status; evidence=$Evidence }
      }

      function ConvertTo-BoolStrict($v) {
        if ($null -eq $v) { return $false }
        if ($v -is [bool]) { return $v }
        if ($v -is [int] -or $v -is [long]) { return ([int]$v -ne 0) }
        $s = $v.ToString().Trim().ToLowerInvariant()
        if ($s -in @('true','1','yes','enabled')) { return $true }
        if ($s -in @('false','0','no','disabled')) { return $false }
        throw "No puedo convertir a boolean: '$v' (tipo=$($v.GetType().FullName))"
      }

      function Normalize-Text([string]$s) {
        if ([string]::IsNullOrWhiteSpace($s)) { return "" }
        $s = $s.ToLowerInvariant()
        $nf = $s.Normalize([Text.NormalizationForm]::FormD)
        $chars = New-Object System.Collections.Generic.List[char]
        foreach ($c in $nf.ToCharArray()) {
          if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
            $chars.Add($c) | Out-Null
          }
        }
        return (-join $chars)
      }

      # Ejecuta comando nativo SIN que PowerShell/WinRM convierta stderr en excepción
      function Invoke-Native {
        param(
          [Parameter(Mandatory=$true)] [string]$File,
          [Parameter(Mandatory=$false)] [string[]]$Args = @()
        )
        $prev = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $out = & $File @Args 2>&1 | Out-String
        $code = $LASTEXITCODE
        $ErrorActionPreference = $prev

        if ($null -eq $out) { $out = "" }

        [pscustomobject]@{
          ExitCode = $code
          Output   = ($out.Trim())
        }
      }

      function Get-PolicyFromSecedit {
        $tmp = Join-Path $env:TEMP ("secpol-export-{0}.inf" -f ([guid]::NewGuid().ToString("N")))
        try {
          & secedit /export /cfg $tmp /areas SECURITYPOLICY | Out-Null
          $inf = Get-Content $tmp -Raw
          $minLen = [int]([regex]::Match($inf,'(?m)^MinimumPasswordLength\s*=\s*(\d+)\s*$').Groups[1].Value)
          $lockTh = [int]([regex]::Match($inf,'(?m)^LockoutBadCount\s*=\s*(\d+)\s*$').Groups[1].Value)
          return [pscustomobject]@{ MinLen=$minLen; Lockout=$lockTh; Source="secedit /export SECURITYPOLICY" }
        } finally {
          Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        }
      }

      function Parse-AuditpolSetting {
        param([string]$RawText)

        $lines = $RawText -split "`r?`n" | Where-Object { $_ -and $_.Trim() -ne "" }
        if ($lines.Count -eq 0) { return $null }

        $line = $lines[-1].Trim()
        $setting = $line
        if ($line -match '^(?<left>.+\S)\s{2,}(?<setting>\S.+)$') {
          $setting = $Matches['setting'].Trim()
        }

        $n = Normalize-Text $setting

		$hasSuccess = ($n -match '\bsuccess\b') -or ($n -match '\bexito\b') -or ($n -match '\bcorrecto\b') -or ($n -match '\bacierto(s)?\b')
		$hasFailure = ($n -match '\bfailure\b') -or ($n -match '\bfallo(s)?\b') -or ($n -match '\berror(es)?\b') -or ($n -match '\berroneo(s)?\b') -or ($n -match '\bincorrecto(s)?\b')
        $noAudit    = ($n -match 'no auditing') -or ($n -match 'sin auditoria')

        if ($noAudit) { $hasSuccess=$false; $hasFailure=$false }

        return [pscustomobject]@{ Line=$line; Setting=$setting; Success=$hasSuccess; Failure=$hasFailure }
      }

      # FIX 0x57 definitivo: no dejar que auditpol “rompa” por stderr; probar candidatos ES/EN/sin acentos
      function Get-AuditpolSubcategory {
        param([Parameter(Mandatory=$true)] [string[]]$Candidates)

        $lastErr = $null
        foreach ($name in $Candidates) {
          $res = Invoke-Native -File "auditpol" -Args @("/get", ('/subcategory:"{0}"' -f $name))
          if ($res.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($res.Output)) {
            $p = Parse-AuditpolSetting -RawText $res.Output
            if ($p) {
              return [pscustomobject]@{
                NameUsed = $name
                Setting  = $p.Setting
                Success  = $p.Success
                Failure  = $p.Failure
              }
            }
          } else {
            $lastErr = $res.Output
          }
        }

        throw "AUDITPOL_GET_FAIL: Ningún candidato funcionó. Último error/salida: $lastErr"
      }

      $out = @()

      # 1) WinRM HTTPS listener ONLY
      try {
        $listeners = Get-ChildItem WSMan:\localhost\Listener -ErrorAction Stop
        $keys = @($listeners | ForEach-Object { ($_.Keys -join ',') })

        $hasHttps = (@($listeners | Where-Object { (($_.Keys -join ',')) -match 'Transport=HTTPS\b' })).Count -gt 0
        $hasHttp  = (@($listeners | Where-Object { (($_.Keys -join ',')) -match 'Transport=HTTP\b'  })).Count -gt 0

        $ok = $hasHttps -and (-not $hasHttp)
        $out += New-Check "WinRM HTTPS" "HTTPS present; HTTP absent" ("HTTPS=$hasHttps HTTP=$hasHttp; Keys=" + ($keys -join ' | ')) ($(if($ok){"OK"}else{"FAIL"})) "WSMan:\localhost\Listener"
      } catch {
        $out += New-Check "WinRM HTTPS" "HTTPS present; HTTP absent" ("ERROR: $($_.Exception.Message)") "FAIL" "WSMan:\localhost\Listener"
      }

      # 2) WinRM hardening
      try {
        $allowRaw = (Get-Item WSMan:\localhost\Service\AllowUnencrypted -ErrorAction Stop).Value
        $basicRaw = (Get-Item WSMan:\localhost\Service\Auth\Basic -ErrorAction Stop).Value
        $allow = ConvertTo-BoolStrict $allowRaw
        $basic = ConvertTo-BoolStrict $basicRaw
        $ok = (-not $allow) -and (-not $basic)
        $out += New-Check "WinRM hardening" "AllowUnencrypted=False; Basic=False" ("AllowUnencrypted=$allowRaw($allow) Basic=$basicRaw($basic)") ($(if($ok){"OK"}else{"FAIL"})) "WSMan:\localhost\Service"
      } catch {
        $out += New-Check "WinRM hardening" "AllowUnencrypted=False; Basic=False" ("ERROR: $($_.Exception.Message)") "FAIL" "WSMan:\localhost\Service"
      }

      # 3) Password/Lockout
      try {
        $p = Get-PolicyFromSecedit
        $ok = ($p.MinLen -ge [int]$Base.PasswordMinLength) -and ($p.Lockout -eq [int]$Base.LockoutThreshold)
        $out += New-Check "Password/Lockout" ("MinLen>="+$Base.PasswordMinLength+"; Lockout="+$Base.LockoutThreshold) ("MinLen=$($p.MinLen) Lockout=$($p.Lockout)") ($(if($ok){"OK"}else{"FAIL"})) $p.Source
      } catch {
        $out += New-Check "Password/Lockout" ("MinLen>="+$Base.PasswordMinLength+"; Lockout="+$Base.LockoutThreshold) ("ERROR: $($_.Exception.Message)") "FAIL" "secedit /export SECURITYPOLICY"
      }

      # 4) Audit policy (FIX 0x57)
      try {
        $logon = Get-AuditpolSubcategory -Candidates @("Logon","Inicio de sesión","Inicio de sesion")
        $lock  = Get-AuditpolSubcategory -Candidates @("Account Lockout","Bloqueo de cuenta")
        $proc  = Get-AuditpolSubcategory -Candidates @("Process Creation","Creación del proceso","Creacion del proceso","Creación de proceso","Creacion de proceso")
        $spec  = Get-AuditpolSubcategory -Candidates @("Special Logon","Inicio de sesión especial","Inicio de sesion especial")

        $okLogon = $logon.Success -and $logon.Failure
        $okLock  = $lock.Success  -and $lock.Failure
        $okProc  = $proc.Success  -and (-not $proc.Failure)
        $okSpec  = $spec.Success  -and (-not $spec.Failure)

        $ok = $okLogon -and $okLock -and $okProc -and $okSpec

        $obs = @(
          "Logon($($logon.NameUsed)) Setting='$($logon.Setting)' S=$($logon.Success) F=$($logon.Failure)",
          "AccountLockout($($lock.NameUsed)) Setting='$($lock.Setting)' S=$($lock.Success) F=$($lock.Failure)",
          "ProcessCreation($($proc.NameUsed)) Setting='$($proc.Setting)' S=$($proc.Success) F=$($proc.Failure)",
          "SpecialLogon($($spec.NameUsed)) Setting='$($spec.Setting)' S=$($spec.Success) F=$($spec.Failure)"
        ) -join "; "

        $out += New-Check "Audit policy" "Logon=S+F; AccountLockout=S+F; ProcessCreation=Success; SpecialLogon=Success" $obs ($(if($ok){"OK"}else{"FAIL"})) "auditpol /get /subcategory:<name>"
      } catch {
        $out += New-Check "Audit policy" "Logon=S+F; AccountLockout=S+F; ProcessCreation=Success; SpecialLogon=Success" ("ERROR: $($_.Exception.Message)") "FAIL" "auditpol /get /subcategory:<name>"
      }

      # 5) EventLog size
      try {
        $sec = (wevtutil gl Security) | Out-String
        $ms = [int64](([regex]::Match($sec,"maxSize:\s*(\d+)")).Groups[1].Value)
        $ok = ($ms -ge [int64]$Base.SecurityMaxBytes)
        $out += New-Check "EventLog size" (">="+$Base.SecurityMaxBytes) ("maxSize=$ms") ($(if($ok){"OK"}else{"FAIL"})) "wevtutil gl Security"
      } catch {
        $out += New-Check "EventLog size" (">="+$Base.SecurityMaxBytes) ("ERROR: $($_.Exception.Message)") "FAIL" "wevtutil gl Security"
      }

      # 6) RDP NLA
      try {
        $reg = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp"
        $nla = (Get-ItemProperty $reg -Name UserAuthentication -ErrorAction Stop).UserAuthentication
        $ok = ($nla -eq 1)
        $out += New-Check "RDP NLA" "UserAuthentication=1" ("UserAuthentication=$nla") ($(if($ok){"OK"}else{"FAIL"})) "RDP-Tcp registry"
      } catch {
        $out += New-Check "RDP NLA" "UserAuthentication=1" ("ERROR: $($_.Exception.Message)") "FAIL" "RDP-Tcp registry"
      }

      # 7) Firewall profiles
      try {
        $fp = Get-NetFirewallProfile | Select-Object Name,Enabled,DefaultInboundAction
        $bad = @(
          $fp | Where-Object {
            ($_.Enabled -ne $true) -or
            ($_.DefaultInboundAction -ne "Block" -and $_.DefaultInboundAction -ne "Bloquear")
          }
        )
        $ok = ($bad.Count -eq 0)
        $out += New-Check "Firewall profiles" "Enabled=True; Inbound=Block" ("OK=$ok") ($(if($ok){"OK"}else{"FAIL"})) "Get-NetFirewallProfile"
      } catch {
        $out += New-Check "Firewall profiles" "Enabled=True; Inbound=Block" ("ERROR: $($_.Exception.Message)") "FAIL" "Get-NetFirewallProfile"
      }

      $out
    }

    foreach ($c in $checks) {
      Add-ResultRow -Machine $t.Name -ComputerName $cn -Control $c.control -Status $c.status -Expected $c.expected -Observed $c.observed -Evidence $c.evidence
    }
  }
  catch {
    Write-Warning "FAIL WinRM/Compliance on $($t.Name) ($cn) : $($_.Exception.Message)"
    Add-ResultRow -Machine $t.Name -ComputerName $cn -Control "Connectivity/WinRM" -Status "FAIL" `
      -Expected "WinRM HTTPS reachable and command execution succeeds" -Observed $_.Exception.Message -Evidence "New-PSSession/Invoke-Command"
    continue
  }
  finally {
    if ($sess) { Remove-PSSession $sess -ErrorAction SilentlyContinue }
  }
}

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
@($all) | ConvertTo-Json -Depth 6 | Out-File (Join-Path $OutDir "compliance-$stamp.json") -Encoding UTF8
@($all) | Export-Csv (Join-Path $OutDir "compliance-$stamp.csv") -NoTypeInformation -Encoding UTF8

$total = @($all).Count
$ok = (@($all) | Where-Object {$_.status -eq "OK"}).Count
$pct = if ($total -gt 0) { [math]::Round(($ok / $total) * 100, 2) } else { 0 }
Write-Host "OK: Compliance report saved. Compliance=$pct% (OK=$ok / Total=$total)"
