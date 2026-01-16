# Controles verificados (scope actual)

Este proyecto verifica 7 controles por máquina (2 máquinas = 14 checks):
- WinRM HTTPS
- WinRM hardening
- Password/Lockout
- Audit policy
- EventLog size
- RDP NLA
- Firewall profiles

Las expectativas se definen en `config/baseline.json` y la verificación se ejecuta con `scripts/verify-compliance.ps1`.
