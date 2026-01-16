[CmdletBinding(SupportsShouldProcess=$true)]
param(
  [Parameter(Mandatory=$true)] [string]$TargetsJson,
  [Parameter(Mandatory=$true)] [string]$BaselineJson
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$cfg  = Get-Content $TargetsJson -Raw | ConvertFrom-Json
$base = Get-Content $BaselineJson -Raw | ConvertFrom-Json

$cred = Get-Credential -Message "Credenciales admin (lab) para WinRM HTTPS"
$sopt = New-PSSessionOption -SkipCACheck -SkipCNCheck -SkipRevocationCheck

foreach ($t in $cfg.Targets) {
  $cn = $t.ComputerName
  Write-Host "`n== Applying baseline on $($t.Name) ($cn) =="

  Invoke-Command -ComputerName $cn -UseSSL -Credential $cred -SessionOption $sopt `
    -ArgumentList $cfg.ManagementAllowedCIDR, $base, $WhatIfPreference `
    -ScriptBlock {
      [CmdletBinding(SupportsShouldProcess=$true)]
      param(
        [string]$AllowedCIDR,
        $Base,
        [bool]$WhatIfPref
      )

      Set-StrictMode -Version Latest
      $ErrorActionPreference = "Stop"
      $WhatIfPreference = $WhatIfPref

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

      function Ensure-RegDword {
        param([string]$Path,[string]$Name,[int]$Value)
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
        $cur = (Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue).$Name
        if ($cur -ne $Value) {
          New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType DWord -Force | Out-Null
          return $true
        }
        return $false
      }

      function Set-AuditSubcategory {
        param(
          [Parameter(Mandatory=$true)] [string[]]$Candidates,
          [ValidateSet("enable","disable")] [string]$Success = "enable",
          [ValidateSet("enable","disable")] [string]$Failure = "enable"
        )

        foreach ($name in $Candidates) {
          $res = Invoke-Native -File "auditpol" -Args @("/set", "/subcategory:$name", "/success:$Success", "/failure:$Failure")
          if ($res.ExitCode -eq 0) { return $name }
        }

        $list = Invoke-Native -File "auditpol" -Args @("/list","/subcategory:*")
        $txt = $list.Output
        if ($null -eq $txt) { $txt = "" }
        $previewLen = [Math]::Min(800, $txt.Length)
        $preview = $txt.Substring(0, $previewLen)

        throw ("AUDITPOL_FAIL: No se pudo configurar ninguna subcategoría. Probé: {0}. " +
               "Ejecuta en la VM: auditpol /list /subcategory:* y ajusta nombres. " +
               "Salida (parcial):`n{1}" -f ($Candidates -join ", "), $preview)
      }

      # Logging (solo cuando NO es WhatIf)
      $logDir = "C:\ProgramData\SecBaseline\Logs"
      $ts = Get-Date -Format "yyyyMMdd-HHmmss"
      if (-not $WhatIfPreference) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        Start-Transcript -Path (Join-Path $logDir "apply-hardening-$ts.log") -Force
      }

      try {
        # 1) Firewall baseline
        if ($PSCmdlet.ShouldProcess("Firewall Profiles", "Enable + default inbound block")) {
          Set-NetFirewallProfile -Profile Domain,Private,Public -Enabled True -DefaultInboundAction Block -DefaultOutboundAction Allow
        }

        # 2) WinRM HTTPS inbound allow SOLO desde host
        $ruleName = "SecBaseline - WinRM HTTPS from HOST"
        if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
          if ($PSCmdlet.ShouldProcess("Firewall", "Allow 5986 from $AllowedCIDR")) {
            New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort 5986 `
              -RemoteAddress $AllowedCIDR -Profile Any | Out-Null
          }
        }

        # 3) WinRM listeners/service hardening (mantener HTTPS; eliminar HTTP)
        if ($PSCmdlet.ShouldProcess("WinRM", "Remove HTTP listener; enforce secure settings")) {
          try {
            Set-Service WinRM -StartupType Automatic
            Start-Service WinRM -ErrorAction SilentlyContinue
          } catch { }

          try {
            Set-Item WSMan:\localhost\Service\AllowUnencrypted -Value $false -ErrorAction Stop
            Set-Item WSMan:\localhost\Service\Auth\Basic       -Value $false -ErrorAction Stop
          } catch {
            Invoke-Native -File "winrm" -Args @("set","winrm/config/service","@{AllowUnencrypted=`"false`"}") | Out-Null
            Invoke-Native -File "winrm" -Args @("set","winrm/config/service/auth","@{Basic=`"false`"}") | Out-Null
          }

          # FIX CRÍTICO: NO usar 'Transport=HTTP' (también matchea HTTPS). Usar \b.
          $http = Get-ChildItem WSMan:\localhost\Listener -ErrorAction SilentlyContinue |
                  Where-Object { (($_.Keys -join ",")) -match 'Transport=HTTP\b' }

          if ($http) {
            $http | Remove-Item -Recurse -Force
          }

          # Defense-in-depth: deshabilitar reglas inbound Allow que abren 5985
          try {
            $rules5985 = @()
            foreach ($r in (Get-NetFirewallRule -Direction Inbound -Action Allow -Enabled True -ErrorAction SilentlyContinue)) {
              $pf = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $r -ErrorAction SilentlyContinue
              if ($pf -and ($pf.LocalPort -match "(^|,|\s)5985($|,|\s)")) {
                $rules5985 += $r
              }
            }
            if ($rules5985.Count -gt 0) {
              $rules5985 | Select-Object -Unique | Disable-NetFirewallRule | Out-Null
            }
          } catch { }
        }

        # 4) RDP NLA
        if ($Base.Rdp.RequireNLA -eq $true) {
          if ($PSCmdlet.ShouldProcess("RDP", "Require NLA")) {
            Ensure-RegDword "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp" "UserAuthentication" 1 | Out-Null
          }
        }

        # 5) Password + lockout
        if ($PSCmdlet.ShouldProcess("Account Policies", "Set min length/history/lockout")) {
          $r1 = Invoke-Native -File "net" -Args @(
            "accounts",
            "/minpwlen:$($Base.Password.MinLength)",
            "/maxpwage:$($Base.Password.MaxAgeDays)",
            "/uniquepw:$($Base.Password.History)"
          )
          if ($r1.ExitCode -ne 0) { throw "NET_ACCOUNTS_FAIL: $($r1.Output)" }

          $r2 = Invoke-Native -File "net" -Args @(
            "accounts",
            "/lockoutthreshold:$($Base.Lockout.Threshold)",
            "/lockoutduration:$($Base.Lockout.DurationMins)",
            "/lockoutwindow:$($Base.Lockout.ResetMins)"
          )
          if ($r2.ExitCode -ne 0) { throw "NET_LOCKOUT_FAIL: $($r2.Output)" }

          # --- SECEDIT (Security Template) ---
          $rootDir = "C:\ProgramData\SecBaseline"
          $secLogs = Join-Path $rootDir "Logs"
          New-Item -ItemType Directory -Path $rootDir -Force | Out-Null
          New-Item -ItemType Directory -Path $secLogs -Force | Out-Null

          $secTs   = Get-Date -Format "yyyyMMdd-HHmmss"
          $infPath = Join-Path $rootDir "secpol.inf"
          $dbPath  = Join-Path $rootDir ("secpol-{0}.sdb" -f $secTs)
          $secLog  = Join-Path $secLogs ("secedit-{0}.log" -f $secTs)

          $inf = (@'
[Unicode]
Unicode=yes
[Version]
signature="$CHICAGO$"
Revision=1
[System Access]
PasswordComplexity = 1
MinimumPasswordLength = {0}
PasswordHistorySize = {1}
LockoutBadCount = {2}
ResetLockoutCount = {3}
LockoutDuration = {4}
'@ -f $Base.Password.MinLength,
               $Base.Password.History,
               $Base.Lockout.Threshold,
               $Base.Lockout.ResetMins,
               $Base.Lockout.DurationMins)

          if (-not $WhatIfPreference) {
            $inf | Out-File $infPath -Encoding Unicode -Force

            $rV = Invoke-Native -File "secedit" -Args @("/validate", $infPath)
            if ($rV.ExitCode -ne 0) { throw "SECEDIT_VALIDATE_FAIL: $($rV.Output)" }

            $r3 = Invoke-Native -File "secedit" -Args @(
              "/configure",
              "/db", $dbPath,
              "/cfg", $infPath,
              "/areas", "securitypolicy",
              "/log", $secLog
            )
            if ($r3.ExitCode -ne 0) { throw "SECEDIT_CONFIGURE_FAIL: $($r3.Output) (ver $secLog)" }
          }
        }

        # 6) Audit policy (EN/ES)
        if ($PSCmdlet.ShouldProcess("Audit Policy", "Enable key subcategories")) {
          $logonName = Set-AuditSubcategory -Candidates @("Logon","Inicio de sesión") -Success enable -Failure enable
          $lockName  = Set-AuditSubcategory -Candidates @("Account Lockout","Bloqueo de cuenta") -Success enable -Failure enable
          $procName  = Set-AuditSubcategory -Candidates @("Process Creation","Creación del proceso","Creación de proceso") -Success enable -Failure disable
          $specName  = Set-AuditSubcategory -Candidates @("Special Logon","Inicio de sesión especial") -Success enable -Failure disable
          Write-Host "AuditPolicy OK: $logonName | $lockName | $procName | $specName"
        }

        # 7) Event log size
        if ($PSCmdlet.ShouldProcess("Event Logs", "Set Security log size")) {
          $r4 = Invoke-Native -File "wevtutil" -Args @("sl","Security","/ms:$($Base.EventLogs.SecurityMaxBytes)")
          if ($r4.ExitCode -ne 0) { throw "WEVTUTIL_FAIL: $($r4.Output)" }
        }

        Write-Host "OK: baseline applied on $env:COMPUTERNAME"
      }
      catch {
        Write-Host "FAIL: baseline apply on $env:COMPUTERNAME -> $($_.Exception.Message)"
        throw
      }
      finally {
        if (-not $WhatIfPreference) {
          try { Stop-Transcript | Out-Null } catch {}
        }
      }
    }
}
