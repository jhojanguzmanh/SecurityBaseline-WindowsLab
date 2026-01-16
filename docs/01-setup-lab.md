# Setup del lab (resumen)

Este repo asume el entorno **ya operativo** como en el proyecto:
- Host: Windows + VirtualBox 7.2.4
- 2× Windows Server 2019
- NICs por VM: NAT (Windows Update) + Host-Only 192.168.56.0/24
- WinRM HTTPS 5986 funcionando

## Validaciones rápidas (Host)
```powershell
Test-NetConnection 192.168.56.21 -Port 5986
Test-NetConnection 192.168.56.22 -Port 5986
```

## TrustedHosts (Host)
> Importante: **no usar `*`**.
```powershell
Set-Item WSMan:\localhost\Client\TrustedHosts -Value "192.168.56.21,192.168.56.22" -Force
Get-Item WSMan:\localhost\Client\TrustedHosts
```

## SessionOption (lab)
```powershell
$sopt = New-PSSessionOption -SkipCACheck -SkipCNCheck -SkipRevocationCheck
```
