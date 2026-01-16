# Ejecutar el pipeline

## 1) Crear tu targets.json (local)
Este archivo **no se commitea**. Cópialo desde el sample:
```powershell
copy .\config\targets.sample.json .\config\targets.json
notepad .\config\targets.json
```

## 2) Ejecutar (one-shot)
```powershell
cd C:\Lab\SecurityBaseline
Set-ExecutionPolicy -Scope Process Bypass -Force
.\run.ps1 -ServeDashboard -OpenDashboard -Label linkedin
```

## 3) Ejecutar por pasos (manual)
```powershell
.\scripts\verify-compliance.ps1 -TargetsJson .\config\targets.json -BaselineJson .\config\baseline.json -OutDir .\reports
.\scripts\patch-status.ps1      -TargetsJson .\config\targets.json -OutDir .\reports
.\scripts\publish-latest.ps1
.\scripts\serve-dashboard.ps1 -Port 8080
```
Dashboard:
- http://localhost:8080/index.html
