#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Gestor de notificaciones que procesa alertas desde stdin o desde un archivo.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_NAME="$(basename -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../lib/common.sh
source "${PROJECT_ROOT}/lib/common.sh"
# shellcheck source=../lib/validators.sh
source "${PROJECT_ROOT}/lib/validators.sh"
# shellcheck source=../lib/notifier.sh
source "${PROJECT_ROOT}/lib/notifier.sh"

# Valores por defecto
STATE_DIR="/var/lib/debian-log-monitor/state"
ALERTS_FILE="/var/log/debian-log-monitor/alerts.log"
MONITOR_LOG_FILE="/var/log/debian-log-monitor/monitor.log"
ALERT_COOLDOWN_SECONDS="300"
ALERT_MIN_SEVERITY="HIGH"
LOG_LEVEL="INFO"
SYSLOG_ENABLED="true"
EMAIL_ENABLED="false"
EMAIL_TO="root@localhost"
WEBHOOK_URL=""

# Opciones CLI
OPT_CONFIG=""
OPT_STATE_DIR=""
OPT_ALERTS_FILE=""
OPT_COOLDOWN=""
OPT_MIN_SEVERITY=""
OPT_INPUT=""
OPT_NO_SYSLOG="false"
OPT_DRY_RUN="false"
OPT_SUMMARY_JSON="false"
OPT_VERBOSE="false"
OPT_QUIET="false"

# Muestra la ayuda de uso del comando.
show_help() {
    cat <<EOF
Uso: ${SCRIPT_NAME} [OPCIONES]

Lee alertas en formato delimitado por '|' desde stdin o --input y aplica
filtro de severidad, control de cooldown y despacho a los canales configurados.

Formato de entrada por linea:
  TIMESTAMP|SEVERITY|RULE_ID|SOURCE|ENTITY|COUNT|DESCRIPTION|SAMPLE

Opciones:
  -c, --config <archivo>       Archivo de configuracion (por defecto: config/monitor.conf)
  -s, --state-dir <dir>        Directorio para archivos de enfriamiento (cooldown)
      --alerts-file <archivo>  Archivo local de bandeja de alertas
      --cooldown <segundos>    Ventana de enfriamiento en segundos
      --min-severity <nivel>   Severidad minima para emitir alertas (LOW|MEDIUM|HIGH|CRITICAL)
      --no-syslog              Desactiva el envio de alertas a syslog
  -i, --input <archivo>        Lee las alertas desde un archivo en lugar de stdin
  -n, --dry-run                Simula el despacho sin escribir alertas ni actualizar cooldown
      --summary-json           Imprime el resumen final en formato JSON en stdout
  -v, --verbose                Activa mensajes de depuracion (DEBUG)
  -q, --quiet                  Suprime el resumen informativo en stderr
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

# Procesa los argumentos de la linea de comandos.
parse_args() {
    while (( $# > 0 )); do
        case "$1" in
            -c|--config)
                require_opt_arg "$1" "${2:-}"
                OPT_CONFIG="$2"
                shift 2
                ;;
            -s|--state-dir)
                require_opt_arg "$1" "${2:-}"
                OPT_STATE_DIR="$2"
                shift 2
                ;;
            --alerts-file)
                require_opt_arg "$1" "${2:-}"
                OPT_ALERTS_FILE="$2"
                shift 2
                ;;
            --cooldown)
                require_opt_arg "$1" "${2:-}"
                OPT_COOLDOWN="$2"
                shift 2
                ;;
            --min-severity)
                require_opt_arg "$1" "${2:-}"
                OPT_MIN_SEVERITY="$2"
                shift 2
                ;;
            --no-syslog)
                OPT_NO_SYSLOG="true"
                shift
                ;;
            -i|--input)
                require_opt_arg "$1" "${2:-}"
                OPT_INPUT="$2"
                shift 2
                ;;
            -n|--dry-run)
                OPT_DRY_RUN="true"
                shift
                ;;
            --summary-json)
                OPT_SUMMARY_JSON="true"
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
}

# Carga configuracion base y aplica sobrescrituras de CLI.
apply_configuration() {
    local default_conf="${PROJECT_ROOT}/config/monitor.conf"

    if [[ -n "$OPT_CONFIG" ]]; then
        load_config_safe "$OPT_CONFIG" || exit "$?"
    elif [[ -r "$default_conf" ]]; then
        load_config_safe "$default_conf" || exit "$?"
    fi

    [[ -n "$OPT_STATE_DIR" ]] && STATE_DIR="$OPT_STATE_DIR"
    [[ -n "$OPT_ALERTS_FILE" ]] && ALERTS_FILE="$OPT_ALERTS_FILE"
    [[ -n "$OPT_COOLDOWN" ]] && ALERT_COOLDOWN_SECONDS="$OPT_COOLDOWN"
    [[ -n "$OPT_MIN_SEVERITY" ]] && ALERT_MIN_SEVERITY="${OPT_MIN_SEVERITY^^}"

    if [[ "$OPT_NO_SYSLOG" == "true" ]]; then
        SYSLOG_ENABLED="false"
    fi

    DLM_LOG_LEVEL="$LOG_LEVEL"
    if [[ "$OPT_VERBOSE" == "true" ]]; then
        DLM_LOG_LEVEL="DEBUG"
    fi
    DLM_QUIET="$OPT_QUIET"
    DLM_LOG_FILE="$MONITOR_LOG_FILE"
}

# Valida parametros de ejecucion y archivo de entrada si fue indicado.
validate_environment() {
    require_commands awk sed date mktemp cksum || exit "$?"
    validate_non_negative_int "$ALERT_COOLDOWN_SECONDS" "ALERT_COOLDOWN_SECONDS" || exit "$?"
    validate_severity "$ALERT_MIN_SEVERITY" || exit "$?"

    if [[ -n "$OPT_INPUT" ]]; then
        validate_file_readable "$OPT_INPUT" "archivo de alertas de entrada" || exit "$?"
    fi

    if [[ "$OPT_DRY_RUN" != "true" ]]; then
        validate_dir_writable "$STATE_DIR" "true" || exit "$?"
        validate_dir_writable "$(dirname -- "$ALERTS_FILE")" "true" || exit "$?"
    fi
}

# Procesa cada linea de alerta del flujo recibido.
process_stream() {
    declare -A stats=(
        [total]=0
        [valid]=0
        [malformed]=0
        [dispatched]=0
        [skipped_severity]=0
        [skipped_cooldown]=0
        [dry_run]=0
    )

    local line_num=0
    local line ts sev rule src ent cnt desc sample status

    while IFS= read -r line || [[ -n "$line" ]]; do
        line_num=$(( line_num + 1 ))
        line="${line%$'\r'}"

        if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]]; then
            continue
        fi

        stats[total]=$(( stats[total] + 1 ))

        # Exigir al menos 7 separadores '|' (8 campos)
        if [[ "$line" != *"|"*"|"*"|"*"|"*"|"*"|"*"|"* ]]; then
            log_warn "Linea ${line_num} malformada (se esperan 8 campos separados por '|'); se omite."
            stats[malformed]=$(( stats[malformed] + 1 ))
            continue
        fi

        IFS='|' read -r ts sev rule src ent cnt desc sample <<< "$line"
        sev="${sev^^}"

        if [[ -z "$ts" || -z "$rule" || -z "$src" || -z "$ent" || -z "$desc" ]]; then
            log_warn "Linea ${line_num} con campos obligatorios vacios; se omite."
            stats[malformed]=$(( stats[malformed] + 1 ))
            continue
        fi

        if [[ ! "$sev" =~ ^(CRITICAL|HIGH|MEDIUM|LOW)$ ]]; then
            log_warn "Linea ${line_num} con severidad invalida '${sev}'; se omite."
            stats[malformed]=$(( stats[malformed] + 1 ))
            continue
        fi

        if [[ ! "$cnt" =~ ^[0-9]+$ ]]; then
            log_warn "Linea ${line_num} con contador invalido '${cnt}'; se omite."
            stats[malformed]=$(( stats[malformed] + 1 ))
            continue
        fi

        stats[valid]=$(( stats[valid] + 1 ))

        dispatch_alert \
            "$STATE_DIR" \
            "$ALERTS_FILE" \
            "$ALERT_COOLDOWN_SECONDS" \
            "$ALERT_MIN_SEVERITY" \
            "$OPT_DRY_RUN" \
            "$ts" \
            "$sev" \
            "$rule" \
            "$src" \
            "$ent" \
            "$cnt" \
            "$desc" \
            "$sample"

        status="${DLM_LAST_ALERT_STATUS:-}"
        if [[ -n "${stats[$status]+x}" ]]; then
            stats["$status"]=$(( stats["$status"] + 1 ))
        fi
    done

    if [[ "$OPT_SUMMARY_JSON" == "true" ]]; then
        printf '{"total":%d,"valid":%d,"malformed":%d,"dispatched":%d,"skipped_severity":%d,"skipped_cooldown":%d,"dry_run":%d}\n' \
            "${stats[total]}" \
            "${stats[valid]}" \
            "${stats[malformed]}" \
            "${stats[dispatched]}" \
            "${stats[skipped_severity]}" \
            "${stats[skipped_cooldown]}" \
            "${stats[dry_run]}"
    elif [[ "$OPT_QUIET" != "true" ]]; then
        printf 'Resumen de alertas: total=%d validas=%d malformadas=%d enviadas=%d omitidas_severidad=%d omitidas_cooldown=%d simulacion=%d\n' \
            "${stats[total]}" \
            "${stats[valid]}" \
            "${stats[malformed]}" \
            "${stats[dispatched]}" \
            "${stats[skipped_severity]}" \
            "${stats[skipped_cooldown]}" \
            "${stats[dry_run]}" >&2
    fi
}

main() {
    setup_traps
    parse_args "$@"
    apply_configuration
    validate_environment

    if [[ -n "$OPT_INPUT" ]]; then
        process_stream < "$OPT_INPUT"
    else
        process_stream
    fi
}

main "$@"
