# Sistema de monitoreo de logs en Debian (`debian-log-monitor`)

Conjunto modular de scripts en Bash para sistemas Debian. Analiza archivos de registro en forma incremental, detecta eventos críticos, envía alertas controladas y genera reportes en texto, Markdown y HTML.

## Qué resuelve

En servidores Linux, revisar `/var/log/auth.log`, `/var/log/syslog` y logs de servicios web a mano tarda tiempo y deja pasar incidentes reales. Este proyecto automatiza esa revisión con reglas configurables y sin reprocesar líneas antiguas en cada ejecución.

El sistema detecta ocho tipos de incidentes por defecto:

1. Intentos repetidos de acceso SSH fallidos desde una misma IP (`SSH_BRUTEFORCE`, severidad `CRITICAL`, umbral 5).
2. Inicio de sesión SSH directo como `root` (`SSH_ROOT_LOGIN`, severidad `HIGH`, umbral 1).
3. Fallos repetidos o intentos no autorizados con `sudo` (`SUDO_AUTH_FAIL`, severidad `HIGH`, umbral 3).
4. Procesos terminados por el kernel por falta de memoria (`KERNEL_OOM`, severidad `CRITICAL`, umbral 1).
5. Errores graves de disco, sistema de archivos EXT4 o kernel (`KERNEL_IO_ERROR`, severidad `CRITICAL`, umbral 1).
6. Particiones sin espacio disponible (`DISK_FULL`, severidad `CRITICAL`, umbral 1).
7. Fallos al iniciar unidades de `systemd` (`SYSTEMD_UNIT_FAIL`, severidad `HIGH`, umbral 1).
8. Picos de respuestas HTTP 5xx en servidores Nginx (`HTTP_5XX_SPIKE`, severidad `MEDIUM`, umbral 5).

## Estructura del proyecto

```text
debian-log-monitor/
├── bin/
│   ├── log_monitor.sh     # Motor principal de lectura incremental y analisis
│   ├── log_alert.sh       # Despachador de alertas por pipe con enfriamiento
│   ├── log_report.sh      # Generador de reportes consolidados (TXT, MD, HTML)
│   ├── log_simulator.sh   # Generador de logs de prueba con formato Debian
│   └── log_setup.sh       # Verificador e instalador para systemd, cron y logrotate
├── config/
│   ├── monitor.conf       # Rutas, umbrales, cooldown y canales de aviso
│   └── rules.conf         # Catalogo de reglas con severidad, umbral y regex
├── deploy/
│   ├── cron/              # Tarea programada lista para /etc/cron.d/
│   ├── logrotate/         # Rotacion semanal de logs propios del monito
│   └── systemd/           # Unidades .service y .timer para Debian
├── docs/
│   └── GUIA_INSTALACION_DEBIAN.md
├── lib/
│   ├── common.sh          # Codigos de salida, logging, traps y bloqueo exclusivo
│   ├── validators.sh      # Validacion de dependencias, config, reglas y disco
│   ├── parser.sh          # Control de inodo/offset y motor awk/sed
│   └── notifier.sh        # Control de cooldown, syslog, bandeja, correo y webhook
└── tests/
    └── run_tests.sh       # Suite automatizada de pruebas en Debian
```

## Requisitos en Debian

- Debian 11, 12 o 13 con Bash 4.3 o superior.
- Utilidades estándar del sistema: `awk`, `sed`, `grep`, `stat`, `tail`, `date`, `mktemp`, `df`, `cksum` y `flock`.
- Opcionales para notificaciones: `logger` (syslog), `mail`/`mailx` o `msmtp` (correo) y `curl` (webhook).

## Inicio rápido en entorno local

Verifica primero que el equipo cumple las dependencias y que la configuración es válida:

```bash
bash bin/log_setup.sh --check
```

Genera un conjunto controlado de logs de prueba en `/tmp/demo_logs` y ejecuta el monitor:

```bash
bash bin/log_simulator.sh --output-dir /tmp/demo_logs --scenario full
bash bin/log_monitor.sh \
  --log-dir /tmp/demo_logs \
  --state-dir /tmp/demo_state \
  --var-dir /tmp/demo_var \
  --lock-file /tmp/demo_monitor.lock \
  --no-syslog \
  --json
```

Genera un reporte consolidado en Markdown o HTML a partir de los eventos detectados:

```bash
bash bin/log_report.sh \
  --input /tmp/demo_var/events.tsv \
  --format html \
  --output /tmp/demo_var/reporte.html
```

## Despliegue automático en Debian

Para instalar el sistema en `/opt/debian-log-monitor` con temporizadores de `systemd` (escaneo cada 5 minutos y reporte diario a las 23:55):

```bash
sudo bash bin/log_setup.sh --install-systemd
```

Si el servidor usa `cron` en lugar de `systemd`:

```bash
sudo bash bin/log_setup.sh --install-cron
```

Consulta los detalles de permisos, personalización de reglas y desinstalación en [docs/GUIA_INSTALACION_DEBIAN.md](docs/GUIA_INSTALACION_DEBIAN.md).

## Códigos de salida

| Código | Constante | Significado |
|---|---|---|
| `0` | `E_OK` | Ejecución completada sin errores |
| `2` | `E_USAGE` | Parámetros o argumentos inválidos |
| `3` | `E_DEPS` | Falta una utilidad externa requerida |
| `4` | `E_CONFIG` | Error de sintaxis o seguridad en `monitor.conf` o `rules.conf` |
| `5` | `E_PERM` | Permisos insuficientes en archivo o directorio |
| `6` | `E_LOCK` | Otra instancia del monitor mantiene el bloqueo activo |
| `7` | `E_IO` | Archivo inexistente, inaccesible o espacio en disco insuficiente |
| `10` | `E_RUNTIME` | Error inesperado en tiempo de ejecución |

## Pruebas y análisis estático

Ejecuta la suite completa y `ShellCheck` desde la raíz del proyecto en Debian:

```bash
shellcheck -x bin/*.sh lib/*.sh tests/run_tests.sh
bash tests/run_tests.sh
```

El flujo de GitHub Actions en `.github/workflows/ci.yml` repite estas mismas validaciones dentro del contenedor oficial `debian:bookworm` en cada push o pull request.
