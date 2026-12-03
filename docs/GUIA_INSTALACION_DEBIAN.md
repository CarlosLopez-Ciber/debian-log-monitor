# Guía de instalación y operación en Debian

Esta guía explica cómo instalar, configurar, automatizar y operar `debian-log-monitor` en servidores Debian 11, 12 o 13.

## 1. Preparar el entorno

Actualiza los índices de paquetes e instala las herramientas recomendadas si faltan en el servidor:

```bash
sudo apt-get update
sudo apt-get install -y bash gawk coreutils util-linux grep sed bsdextrautils logrotate
```

Si quieres enviar alertas por correo electrónico, instala `mailutils` o `msmtp`. Si quieres usar un webhook HTTP, instala `curl`.

## 2. Validar el sistema antes de instala

Clona el repositorio y ejecuta la revisión previa sin privilegios de administrador:

```bash
git clone https://github.com/CarlosLopez-Ciber/debian-log-monitor.git
cd debian-log-monito
bash bin/log_setup.sh --check
```

El script comprueba que el sistema es Debian, revisa Bash, busca cada utilidad obligatoria y valida la sintaxis de `config/monitor.conf` y `config/rules.conf`.

## 3. Instalar con systemd (opción recomendada)

Para simular el despliegue sin escribir cambios en el disco, agrega `--dry-run`:

```bash
sudo bash bin/log_setup.sh --install-systemd --dry-run
```

Cuando el resumen sea correcto, ejecuta la instalación real:

```bash
sudo bash bin/log_setup.sh --install-systemd
```

El instalador realiza estas tareas en orden:

1. Copia los scripts y librerías a `/opt/debian-log-monitor`.
2. Copia la configuración y el catálogo de reglas a `/etc/debian-log-monitor`.
3. Crea `/var/lib/debian-log-monitor/state` y `/var/log/debian-log-monitor/reports` con permisos `0750`.
4. Instala las unidades `debian-log-monitor.service`, `debian-log-monitor.timer`, `debian-log-report.service` y `debian-log-report.timer` en `/etc/systemd/system/`.
5. Instala la política de rotación semanal en `/etc/logrotate.d/debian-log-monitor`.
6. Recarga `systemd` y habilita ambos temporizadores.

Comprueba el estado de los temporizadores activos con:

```bash
systemctl list-timers 'debian-log-*'
```

## 4. Instalar con cron (alternativa)

En contenedores o servidores sin `systemd`, instala la tarea programada en `/etc/cron.d/`:

```bash
sudo bash bin/log_setup.sh --install-cron
```

El archivo `/etc/cron.d/debian-log-monitor` ejecuta el monitor cada 5 minutos y genera el reporte diario en HTML a las 23:55.

## 5. Personalizar configuración y reglas

Edita `/etc/debian-log-monitor/monitor.conf` para ajustar:

- `LOG_FILES`: lista de rutas separadas por coma que el monitor revisa en cada ciclo.
- `ALERT_MIN_SEVERITY`: nivel mínimo que dispara aviso (`CRITICAL`, `HIGH`, `MEDIUM` o `LOW`).
- `ALERT_COOLDOWN_SECONDS`: tiempo en segundos para suprimir alertas repetidas de la misma regla y entidad.
- `EMAIL_ENABLED` y `EMAIL_TO`: activación y destinatario del envío por correo.
- `WEBHOOK_URL`: dirección HTTP opcional para recibir alertas en JSON.

Cada línea activa en `/etc/debian-log-monitor/rules.conf` sigue este esquema de siete campos separados por `|`:

```text
RULE_ID|SEVERITY|THRESHOLD|SOURCE_GLOB|EXTRACT_MODE|REGEX|DESCRIPTION
```

Los modos de extracción válidos son `ip`, `user`, `unit`, `status` y `none`. Antes de pasar cambios a producción, valida las reglas con `bash bin/log_setup.sh --check`.

## 6. Operación diaria y desinstalación

Para consultar las alertas guardadas en el servidor:

```bash
tail -n 20 /var/log/debian-log-monitor/alerts.log
```

Para generar un reporte semanal en Markdown bajo demanda:

```bash
/opt/debian-log-monitor/bin/log_report.sh \
  --config /etc/debian-log-monitor/monitor.conf \
  --period weekly \
  --format md
```

Para retirar el servicio instalado conservando un respaldo de la configuración y del historial:

```bash
sudo bash bin/log_setup.sh --uninstall --backup
```
