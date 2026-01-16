# Demo guide (90–150s)

## Preparación
- Cierra notificaciones.
- Deja listo:
  - PowerShell: `cd C:\Lab\SecurityBaseline`
  - Navegador: `http://localhost:8080/index.html`

## Guion (orden recomendado)
1) (0–10s) Título en pantalla: *Security Baseline & Patch Compliance (Windows Lab)*
2) (10–35s) Mostrar estructura del repo + mencionar WinRM HTTPS 5986.
3) (35–70s) Ejecutar `./run.ps1` (pipeline completo).
4) (70–110s) Abrir dashboard y enseñar:
   - `runId: 20260115-235823`
   - `Compliance: 100% (14/14)`
   - `Patch: pending updates total=14, reboot pending=0`
5) (110–130s) Mostrar que se generan zips (sin abrirlos).
6) (130–150s) Cierre: repo + feedback.

## Capturas recomendadas (nombres)
- `01_repo_structure.png`
- `02_run_ps1_start.png`
- `03_dashboard_overview.png`
- `04_dashboard_compliance.png`
- `05_dashboard_patch.png`
- `06_release_artifacts.png`
