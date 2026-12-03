# Historial de cambios

## [1.0.0] - 2026-12-02

### Agregado

- Librerías reutilizables en `lib/` (`common.sh`, `validators.sh`, `parser.sh`, `notifier.sh`) con `set -Eeuo pipefail`, `trap` de limpieza, validación estricta de configuración y bloqueo exclusivo con `flock`.
- Configuración desacoplada en `config/monitor.conf` y catálogo de ocho reglas críticas para Debian en `config/rules.conf`.
- Scripts ejecutables en `bin/` (`log_monitor.sh`, `log_alert.sh`, `log_report.sh`, `log_simulator.sh`, `log_setup.sh`) con lectura incremental por inodo/offset, soporte a rotación de logs, enfriamiento anti-tormenta y reportes en TXT, Markdown y HTML.
- Integración nativa con Debian mediante unidades `systemd`, tarea `/etc/cron.d/` y política `logrotate` en `deploy/`.
- Suite automatizada de 16 pruebas en `tests/run_tests.sh` y pipeline CI en `.github/workflows/ci.yml` sobre `debian:bookworm`.
- Documentación operativa en `README.md`, `docs/GUIA_INSTALACION_DEBIAN.md` y `CONTRIBUTING.md`.
