# Checklist (pre-run + pre-publicación)

## Antes de ejecutar (Host)
- [ ] PowerShell abierto como usuario con permisos.
- [ ] Conectividad Host-Only OK a las VMs (ping / Test-NetConnection 5986).
- [ ] WinRM HTTPS 5986 funcionando.
- [ ] TrustedHosts **sin `*`** (solo IPs de lab).
- [ ] `config/targets.json` existe (no se commitea; copia desde `config/targets.sample.json`).

## Ejecutar pipeline
- [ ] `cd C:\Lab\SecurityBaseline`
- [ ] `Set-ExecutionPolicy -Scope Process Bypass -Force`
- [ ] `./run.ps1 -ServeDashboard -OpenDashboard -Label linkedin`

## Antes de publicar en GitHub
- [ ] No hay artefactos generados en git (`reports/_latest`, `reports/_history`, `releases`, `evidence/runlogs`, `*.zip`).
- [ ] No se sube `config/targets.json` (solo sample).
- [ ] README actualizado (Quickstart + métricas reales).
- [ ] Tag `v1.0.0` creado.

## Antes de publicar en LinkedIn
- [ ] Demo (90–150s) sin IPs/usuarios visibles.
- [ ] Capturas guardadas en `screenshots/` (ver `DEMO_GUIDE.md`).
- [ ] Repo link probado.
