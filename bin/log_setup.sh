#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Instalador, verificador y desinstalador idempotente para debian-log-monitor en Debian Linux.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_NAME="$(basename -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../lib/common.sh
source "${PROJECT_ROOT}/lib/common.sh"
# shellcheck source=../lib/validators.sh
source "${PROJECT_ROOT}/lib/validators.sh"

# Opciones CLI
OPT_ACTION=""
OPT_PREFIX="/opt/debian-log-monitor"
OPT_CONFIG_DIR="/etc/debian-log-monitor"
OPT_VAR_LIB="/var/lib/debian-log-monitor"
OPT_VAR_LOG="/var/log/debian-log-monitor"
OPT_BACKUP="false"
OPT_DRY_RUN="false"
OPT_VERBOSE="false"
OPT_QUIET="false"

# Muestra la ayuda de uso del comando.
show_help() {
    cat <<EOF
Uso: ${SCRIPT_NAME} <ACCION> [OPCIONES]

Verifica requisitos en Debian o instala y desinstala debian-log-monitor
con unidades de systemd o tareas programadas de cron.

Acciones (elige exactamente una):
      --check                  Verifica SO Debian, Bash >= 4, comandos, configuracion,
                               reglas, permisos y estado de systemd/cron (sin root)
      --install-systemd        Instala el proyecto, logrotate y unidades systemd (requiere root)
      --install-cron           Instala el proyecto, logrotate y tarea cron (requiere root)
      --uninstall              Deshabilita servicios/cron y elimina archivos instalados (requiere root)

Opciones:
      --prefix <dir>           Directorio de instalacion (por defecto: /opt/debian-log-monitor)
      --backup                 Con --uninstall, guarda un respaldo tar.gz antes de borrar datos
  -n, --dry-run                Muestra las acciones sin modificar el sistema
  -v, --verbose                Activa mensajes de depuracion (DEBUG)
  -q, --quiet                  Suprime mensajes informativos
  -h, --help                   Muestra esta ayuda y termina
  -V, --version                Muestra la version del programa y termina
EOF
}

# Muestra la version actual del script.
show_version() {
    printf '%s %s\n' "$SCRIPT_NAME" "$DLM_VERSION"
}

# Verifica que una opcion reciba un valor no vacio.
require_opt_arg() {
    local opt_name="$1"
    local opt_val="${2:-}"
    if [[ -z "$opt_val" ]]; then
        die "${E_USAGE}" "La opcion '${opt_name}' requiere un argumento."
    fi
}

# Registra la accion seleccionada impidiendo multiples acciones a la vez.
set_action() {
    local action="$1"
    if [[ -n "$OPT_ACTION" ]]; then
        die "${E_USAGE}" "Solo se permite una accion por ejecucion (--check, --install-systemd, --install-cron o --uninstall)."
    fi
    OPT_ACTION="$action"
}

# Procesa los argumentos de la linea de comandos.
parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            --check)
                set_action "check"
                shift
                ;;
            --install-systemd)
                set_action "install-systemd"
                shift
                ;;
            --install-cron)
                set_action "install-cron"
                shift
                ;;
            --uninstall)
                set_action "uninstall"
                shift
                ;;
            --prefix)
                require_opt_arg "$1" "${2:-}"
                OPT_PREFIX="$2"
                shift 2
                ;;
            --backup)
                OPT_BACKUP="true"
                shift
                ;;
            -n|--dry-run)
                OPT_DRY_RUN="true"
                shift
                ;;
            -v|--verbose)
                OPT_VERBOSE="true"
                shift
                ;;
            -q|--quiet)
                OPT_QUIET="true"
                shift
                ;;
            -h|--help)
                show_help
                exit "${E_OK}"
                ;;
            -V|--version)
                show_version
                exit "${E_OK}"
                ;;
            --)
                shift
                break
                ;;
            -*)
                die "${E_USAGE}" "Opcion desconocida: '${1}'. Usa --help para ver las opciones."
                ;;
            *)
                die "${E_USAGE}" "Argumento posicional no esperado: '${1}'."
                ;;
        esac
    done

    if (( $# > 0 )); then
        die "${E_USAGE}" "Argumentos adicionales no esperados: '$*'."
    fi

    if [[ -z "$OPT_ACTION" ]]; then
        die "${E_USAGE}" "Debes indicar una accion (--check, --install-systemd, --install-cron o --uninstall)."
    fi

    # Proteger contra prefijos peligrosos
    OPT_PREFIX="${OPT_PREFIX%/}"
    if [[ -z "$OPT_PREFIX" || "$OPT_PREFIX" == "/" || "$OPT_PREFIX" == "/usr" || "$OPT_PREFIX" == "/etc" || "$OPT_PREFIX" == "/var" ]]; then
        die "${E_USAGE}" "Prefijo de instalacion no permitido: '${OPT_PREFIX:-/}'."
    fi
}

# Ejecuta un comando o lo imprime si esta activo --dry-run.
run_cmd() {
    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        log_info "[SIMULACION] $*"
        return "${E_OK}"
    fi
    "$@"
}

# Exige privilegios de root para operaciones de instalacion o desinstalacion.
ensure_root() {
    if (( EUID != 0 )); then
        if [[ "$OPT_DRY_RUN" == "true" ]]; then
            log_warn "Modo simulacion sin privilegios de root; la ejecucion real requiere sudo."
            return "${E_OK}"
        fi
        die "${E_PERM}" "Esta accion requiere privilegios de root. Ejecuta el comando con sudo."
    fi
}

# Verifica requisitos del entorno Debian, configuracion, reglas y servicios.
run_check() {
    local failures=0
    local warnings=0

    printf 'Verificacion del entorno debian-log-monitor (v%s)\n' "$DLM_VERSION"
    printf '====================================================\n'

    # 1. Sistema operativo Debian
    if [[ -r /etc/os-release ]]; then
        local os_id os_pretty
        os_id="$(awk -F= '$1=="ID" { gsub(/"/, "", $2); print $2 }' /etc/os-release)"
        os_pretty="$(awk -F= '$1=="PRETTY_NAME" { gsub(/"/, "", $2); print $2 }' /etc/os-release)"
        if [[ "$os_id" == "debian" ]]; then
            printf '[OK]   Sistema operativo: %s\n' "${os_pretty:-Debian}"
        else
            printf '[WARN] Sistema operativo no es Debian oficial (%s).\n' "${os_pretty:-desconocido}"
            warnings=$(( warnings + 1 ))
        fi
    else
        printf '[WARN] No se encontro /etc/os-release para identificar el sistema.\n'
        warnings=$(( warnings + 1 ))
    fi

    # 2. Version de Bash >= 4
    local bash_major="${BASH_VERSINFO[0]:-0}"
    if (( bash_major >= 4 )); then
        printf '[OK]   Version de Bash: %s\n' "${BASH_VERSION}"
    else
        printf '[FAIL] Se requiere Bash >= 4.0 (detectado: %s).\n' "${BASH_VERSION:-desconocido}"
        failures=$(( failures + 1 ))
    fi

    # 3. Comandos obligatorios
    local -a req_cmds=(awk sed grep stat tail head sort date mktemp df cksum flock)
    local -a missing_cmds=()
    local cmd
    for cmd in "${req_cmds[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing_cmds+=("$cmd")
        fi
    done
    if (( ${#missing_cmds[@]} == 0 )); then
        printf '[OK]   Comandos obligatorios disponibles (%d verificados).\n' "${#req_cmds[@]}"
    else
        printf '[FAIL] Faltan comandos obligatorios: %s\n' "${missing_cmds[*]}"
        failures=$(( failures + 1 ))
    fi

    # Comandos opcionales
    if command -v logger >/dev/null 2>&1; then
        printf '[OK]   Comando opcional disponible: logger (syslog)\n'
    else
        printf '[WARN] Comando opcional ausente: logger (envio a syslog no disponible)\n'
        warnings=$(( warnings + 1 ))
    fi

    # 4. Validacion de config/monitor.conf y config/rules.conf
    local conf_file="${PROJECT_ROOT}/config/monitor.conf"
    local rules_file="${PROJECT_ROOT}/config/rules.conf"

    if validate_config_file "$conf_file" && ( load_config_safe "$conf_file" ); then
        printf '[OK]   Configuracion valida: %s\n' "$conf_file"
    else
        printf '[FAIL] Configuracion invalida: %s\n' "$conf_file"
        failures=$(( failures + 1 ))
    fi

    if validate_rules_file "$rules_file"; then
        printf '[OK]   Archivo de reglas valido: %s\n' "$rules_file"
    else
        printf '[FAIL] Archivo de reglas invalido: %s\n' "$rules_file"
        failures=$(( failures + 1 ))
    fi

    # 5. Permisos de ejecucion en bin/*.sh
    local -a bin_scripts=(
        "${PROJECT_ROOT}/bin/log_monitor.sh"
        "${PROJECT_ROOT}/bin/log_alert.sh"
        "${PROJECT_ROOT}/bin/log_report.sh"
        "${PROJECT_ROOT}/bin/log_simulator.sh"
        "${PROJECT_ROOT}/bin/log_setup.sh"
    )
    local script non_exec=0
    for script in "${bin_scripts[@]}"; do
        if [[ ! -f "$script" ]]; then
            printf '[FAIL] Script faltante: %s\n' "$script"
            failures=$(( failures + 1 ))
        elif [[ ! -x "$script" ]]; then
            printf '[WARN] Script sin permiso de ejecucion (+x): %s\n' "$script"
            non_exec=$(( non_exec + 1 ))
            warnings=$(( warnings + 1 ))
        fi
    done
    if (( non_exec == 0 )); then
        printf '[OK]   Permisos de ejecucion correctos en bin/*.sh.\n'
    fi

    # 6. Estado de systemd y cron
    if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
        printf '[OK]   systemd activo en el sistema.\n'
    elif command -v systemctl >/dev/null 2>&1; then
        printf '[WARN] systemctl esta instalado pero systemd no esta activo como PID 1.\n'
        warnings=$(( warnings + 1 ))
    else
        printf '[WARN] systemd no esta disponible en este entorno.\n'
        warnings=$(( warnings + 1 ))
    fi

    if command -v cron >/dev/null 2>&1 || [[ -d /etc/cron.d ]]; then
        printf '[OK]   Soporte de cron detectado (/etc/cron.d).\n'
    else
        printf '[WARN] cron no detectado en el sistema.\n'
        warnings=$(( warnings + 1 ))
    fi

    printf '====================================================\n'
    printf 'Resultado: %d error(es), %d advertencia(s).\n' "$failures" "$warnings"

    if (( failures > 0 )); then
        return "${E_CONFIG}"
    fi
    return "${E_OK}"
}

# Copia archivos base, configuracion por defecto, directorios y regla de logrotate.
install_base_files() {
    ensure_root

    validate_config_file "${PROJECT_ROOT}/config/monitor.conf" || exit "$?"
    validate_rules_file "${PROJECT_ROOT}/config/rules.conf" || exit "$?"

    log_info "Instalando archivos base en ${OPT_PREFIX}..."
    run_cmd install -d -m 0755 "${OPT_PREFIX}" "${OPT_PREFIX}/bin" "${OPT_PREFIX}/lib" "${OPT_PREFIX}/config"
    run_cmd install -d -m 0750 "${OPT_CONFIG_DIR}" "${OPT_VAR_LIB}" "${OPT_VAR_LIB}/state" "${OPT_VAR_LOG}" "${OPT_VAR_LOG}/reports"

    local f base
    for f in "${PROJECT_ROOT}"/bin/*.sh; do
        base="$(basename -- "$f")"
        run_cmd install -m 0755 "$f" "${OPT_PREFIX}/bin/${base}"
    done

    for f in "${PROJECT_ROOT}"/lib/*.sh; do
        base="$(basename -- "$f")"
        run_cmd install -m 0644 "$f" "${OPT_PREFIX}/lib/${base}"
    done

    for f in monitor.conf rules.conf; do
        run_cmd install -m 0644 "${PROJECT_ROOT}/config/${f}" "${OPT_PREFIX}/config/${f}"
        if [[ -f "${OPT_CONFIG_DIR}/${f}" ]]; then
            log_info "Configuracion existente conservada: ${OPT_CONFIG_DIR}/${f}"
        else
            run_cmd install -m 0640 "${PROJECT_ROOT}/config/${f}" "${OPT_CONFIG_DIR}/${f}"
        fi
    done

    # Instalar regla de logrotate si existe en deploy/logrotate/
    local logrotate_dir="${PROJECT_ROOT}/deploy/logrotate"
    if [[ -d "$logrotate_dir" ]]; then
        local prev_nullglob=0
        shopt -q nullglob && prev_nullglob=1
        shopt -s nullglob
        local -a lr_files=("${logrotate_dir}"/*)
        (( prev_nullglob == 0 )) && shopt -u nullglob

        if (( ${#lr_files[@]} > 0 )); then
            run_cmd install -d -m 0755 /etc/logrotate.d
            for f in "${lr_files[@]}"; do
                [[ -f "$f" ]] || continue
                base="$(basename -- "$f")"
                run_cmd install -m 0644 "$f" "/etc/logrotate.d/${base}"
            done
        fi
    else
        log_warn "No se encontro ${logrotate_dir}; se omite instalacion de logrotate."
    fi
}

# Instala un archivo de plantilla reemplazando la ruta por defecto con OPT_PREFIX.
install_rendered_template() {
    local src_file="$1"
    local dst_file="$2"
    local mode="$3"

    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        log_info "[SIMULACION] Instalar plantilla ${src_file} -> ${dst_file} (modo ${mode}, prefijo ${OPT_PREFIX})"
        return "${E_OK}"
    fi

    local tmp_tpl=""
    make_temp_file "dlm_tpl" tmp_tpl || exit "${E_IO}"
    sed "s|/opt/debian-log-monitor|${OPT_PREFIX}|g" -- "$src_file" > "$tmp_tpl"
    install -m "$mode" "$tmp_tpl" "$dst_file"
}

# Instala el proyecto y habilita unidades de systemd.
run_install_systemd() {
    install_base_files

    local systemd_src="${PROJECT_ROOT}/deploy/systemd"
    if [[ ! -d "$systemd_src" ]]; then
        die "${E_IO}" "No existe el directorio de unidades systemd: ${systemd_src}"
    fi

    local prev_nullglob=0
    shopt -q nullglob && prev_nullglob=1
    shopt -s nullglob
    local -a unit_files=("${systemd_src}"/*.service "${systemd_src}"/*.timer)
    (( prev_nullglob == 0 )) && shopt -u nullglob

    if (( ${#unit_files[@]} == 0 )); then
        die "${E_IO}" "No se encontraron archivos .service o .timer en ${systemd_src}."
    fi

    run_cmd install -d -m 0755 /etc/systemd/system

    local unit base
    local -a installed_timers=()
    for unit in "${unit_files[@]}"; do
        base="$(basename -- "$unit")"
        install_rendered_template "$unit" "/etc/systemd/system/${base}" 0644
        if [[ "$base" == *.timer ]]; then
            installed_timers+=("$base")
        fi
    done

    if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
        run_cmd systemctl daemon-reload
        for base in "${installed_timers[@]}"; do
            run_cmd systemctl enable --now "$base"
        done
        log_info "Unidades systemd instaladas y timers habilitados."
    else
        log_warn "Unidades copiadas en /etc/systemd/system, pero systemd no esta activo para recargarlas."
    fi
}

# Instala el proyecto y configura la tarea programada en /etc/cron.d.
run_install_cron() {
    install_base_files

    local cron_src="${PROJECT_ROOT}/deploy/cron/debian-log-monitor.cron"
    if [[ ! -f "$cron_src" ]]; then
        die "${E_IO}" "No existe el archivo de cron esperado: ${cron_src}"
    fi

    run_cmd install -d -m 0755 /etc/cron.d
    install_rendered_template "$cron_src" "/etc/cron.d/debian-log-monitor" 0644
    log_info "Tarea cron instalada en /etc/cron.d/debian-log-monitor."
}

# Deshabilita servicios, borra archivos desplegados y respalda datos si se solicito.
run_uninstall() {
    ensure_root

    if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
        local unit
        for unit in \
            debian-log-monitor.timer \
            debian-log-report.timer \
            debian-log-monitor-report.timer \
            debian-log-monitor.service \
            debian-log-report.service \
            debian-log-monitor-report.service; do
            if systemctl list-unit-files "$unit" >/dev/null 2>&1; then
                run_cmd systemctl disable --now "$unit" || true
            fi
        done
    fi

    local unit_path
    for unit_path in \
        /etc/systemd/system/debian-log-monitor.service \
        /etc/systemd/system/debian-log-monitor.timer \
        /etc/systemd/system/debian-log-report.service \
        /etc/systemd/system/debian-log-report.timer \
        /etc/systemd/system/debian-log-monitor-report.service \
        /etc/systemd/system/debian-log-monitor-report.timer; do
        if [[ -e "$unit_path" ]]; then
            run_cmd rm -f -- "$unit_path"
        fi
    done

    if [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
        run_cmd systemctl daemon-reload || true
    fi

    if [[ -e /etc/cron.d/debian-log-monitor ]]; then
        run_cmd rm -f -- /etc/cron.d/debian-log-monitor
    fi

    if [[ -e /etc/logrotate.d/debian-log-monitor ]]; then
        run_cmd rm -f -- /etc/logrotate.d/debian-log-monitor
    fi

    if [[ "$OPT_BACKUP" == "true" ]]; then
        local -a to_backup=()
        [[ -d "$OPT_CONFIG_DIR" ]] && to_backup+=("$OPT_CONFIG_DIR")
        [[ -d "$OPT_VAR_LIB" ]] && to_backup+=("$OPT_VAR_LIB")
        [[ -d "$OPT_VAR_LOG" ]] && to_backup+=("$OPT_VAR_LOG")

        if (( ${#to_backup[@]} > 0 )); then
            local stamp backup_file
            stamp="$(date '+%Y%m%d_%H%M%S')"
            backup_file="/var/backups/debian-log-monitor-${stamp}.tar.gz"
            run_cmd install -d -m 0750 /var/backups
            run_cmd tar -czf "$backup_file" "${to_backup[@]}"
            log_info "Respaldo creado en: ${backup_file}"
        else
            log_info "No existen directorios de datos o configuracion para respaldar."
        fi
    fi

    if [[ -d "$OPT_PREFIX" ]]; then
        run_cmd rm -rf -- "$OPT_PREFIX"
    fi

    log_info "Desinstalacion completada (prefijo: ${OPT_PREFIX})."
}

main() {
    setup_traps
    parse_args "$@"

    if [[ "$OPT_VERBOSE" == "true" ]]; then
        DLM_LOG_LEVEL="DEBUG"
    fi
    DLM_QUIET="$OPT_QUIET"

    case "$OPT_ACTION" in
        check)
            run_check
            ;;
        install-systemd)
            run_install_systemd
            ;;
        install-cron)
            run_install_cron
            ;;
        uninstall)
            run_uninstall
            ;;
    esac
}

main "$@"
