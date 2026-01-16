# Security Baseline & Patch Compliance (Windows Lab)

Mini-proyecto **SecOps/Cloud Security** en laboratorio para demostrar:
- Hardening (baseline) en Windows Server
- Verificación de compliance contra baseline (`baseline.json`)
- Estado de parches (inventario + pending updates)
- Publicación de `_latest` + histórico (`runs.json`)
- Dashboard estático servido por HTTP local

## Lab (estado real)
- Host: Windows + VirtualBox 7.2.4
- VMs: 2× Windows Server 2019
- NICs por VM: NAT (Windows Update) + Host-Only 192.168.56.0/24
- WinRM HTTPS 5986 funcionando
- TrustedHosts (host): solo IPs del lab (sin usar `*`)

## Resultados (último run — real)
- runId: **20260115-235823**
- Compliance: **100% (14/14 OK)** en 2 máquinas (**7 controles por máquina**)
- Patch: **pending updates total=14**, **reboot pending=0**
- Histórico runs: **4**

## Checks verificados
WinRM HTTPS, WinRM hardening, Password/Lockout, Audit policy, EventLog size, RDP NLA, Firewall profiles.

---

## Estructura del repo
- `config/` baseline + `targets.sample.json` (tu `targets.json` real NO se commitea)
- `scripts/` pipeline PowerShell
- `dashboards/` dashboard HTML
- `docs/` guías paso a paso
- `examples/` salidas anonimizadas (opcional)

## Quickstart
1) Crea tu `targets.json` (local):
```powershell
copy .\config\targets.sample.json .\config\targets.json
notepad .\config\targets.json
```

2) Ejecuta el orquestador:
```powershell
cd C:\Lab\SecurityBaseline
Set-ExecutionPolicy -Scope Process Bypass -Force
.\run.ps1 -ServeDashboard -OpenDashboard -Label linkedin
```

Dashboard:
- http://localhost:8080/index.html

## Docs
- `docs/02-run-pipeline.md`
- `docs/03-hardening-controls.md`
- `docs/04-evidence-pack.md`
- `docs/05-privacy-redaction.md`

## Nota de privacidad
Este repo está preparado para GitHub: no incluye zips/logs generados ni IPs reales en `targets.json`.

## Demo / Release
- Release v1.0.0: https://github.com/jhojanguzmanh/SecurityBaseline-WindowsLab/releases/tag/v1.0.0
