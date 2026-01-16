# Evidence pack y SUBMIT zip

## Qué genera
- Evidence pack: `SecurityBaseline-evidence-<runId>-<label>.zip`
- SUBMIT zip: `SecurityBaseline-SUBMIT-<runId>.zip`

Ambos se generan cuando ejecutas `run.ps1`.

## Notas
- Los zips **no se commitean** (ver `.gitignore`).
- El SUBMIT zip es un paquete “todo en uno” para compartir evidencia (incluye `_latest`, `_history`, baseline, targets y logs de ejecución).
