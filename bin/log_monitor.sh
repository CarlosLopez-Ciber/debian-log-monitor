#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Motor principal de escaneo incremental de logs para Debian Linux.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_NAME="$(basename -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../lib/common.sh
source "${PROJECT_ROOT}/lib/common.sh"
# shellcheck source=../lib/validators.sh
source "${PROJECT_ROOT}/lib/validators.sh"
# shellcheck source=../lib/parser.sh
source "${PROJECT_ROOT}/lib/parser.sh"
# shellcheck source=../lib/notifier.sh
source "${PROJECT_ROOT}/lib/notifier.sh"

# Valores por defecto de configuracion (sobrescritos por monitor.conf y flags CLI)
LOG_FILES="/var/log/auth.log,/var/log/syslog"
LOG_DIR=""
RULES_FILE="config/rules.conf"
VAR_DIR="/var/lib/debian-log-monitor"
STATE_DIR="/var/lib/debian-log-monitor/state"
MONITOR_LOG_FILE="/var/log/debian-log-monitor/monitor.log"
ALERTS_FILE="/var/log/debian-log-monitor/alerts.log"
EVENTS_FILE="/var/lib/debian-log-monitor/events.tsv"
LOCK_FILE="/tmp/debian-log-monitor.lock"
MIN_DISK_FREE_MB="50"
ALERT_MIN_SEVERITY="HIGH"
ALERT_COOLDOWN_SECONDS="300"
LOG_LEVEL="INFO"
SYSLOG_ENABLED="true"

# Opciones recibidas por linea de comandos
OPT_CONFIG="${PROJECT_ROOT}/config/monitor.conf"
OPT_RULES=""
OPT_LOG_DIR=""
OPT_LOG_FILES=""
OPT_STATE_DIR=""
OPT_VAR_DIR=""
OPT_ALERTS_FILE=""
OPT_EVENTS_FILE=""
OPT_LOCK_FILE=""
OPT_COOLDOWN=""
OPT_MIN_SEVERITY=""
OPT_FROM_START="false"
OPT_NO_SYSLOG="false"
OPT_DRY_RUN="false"
OPT_JSON="false"
OPT_VERBOSE="false"
OPT_QUIET="false"

# Muestra la ayuda de uso del comando.
show_help() {
    cat <<EOF
Uso: ${SCRIPT_NAME} [OPCIONES]

Analiza archivos de log de forma incremental, aplica reglas de deteccion,
registra incidentes en formato TSV y envia alertas mediante bin/log_alert.sh.

Opciones:
  -c, --config <archivo>       Archivo de configuracion (por defecto: config/monitor.conf)
  -r, --rules <archivo>        Sobrescribe el archivo de reglas (RULES_FILE)
  -d, --log-dir <dir>          Escanea archivos *.log dentro del directorio indicado
  -f, --log-files <lista>      Lista de archivos de log separados por coma
  -s, --state-dir <dir>        Directorio para guardar offsets e inodos
  -o, --var-dir <dir>          Directorio base de datos (ajusta events.tsv y alerts.log)
      --alerts-file <archivo>  Ruta de la bandeja local de alertas
      --events-file <archivo>  Ruta del historial de eventos en formato TSV
      --lock-file <archivo>    Ruta del archivo de bloqueo exclusivo
      --cooldown <segundos>    Tiempo minimo entre alertas repetidas
      --min-severity <nivel>   Severidad minima para alertar (LOW|MEDIUM|HIGH|CRITICAL)
      --from-start             Lee los logs desde el byte 0 sin usar estado previo
      --no-syslog              Desactiva el envio de alertas a syslog
  -n, --dry-run                Simula el analisis sin modificar estado ni emitir alertas
  -j, --json                   Imprime el resumen final en formato JSON en stdout
  -v, --verbose                Activa mensajes de depuracion (DEBUG)
  -q, --quiet                  Reduce la salida informativa en consola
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
            -r|--rules)
                require_opt_arg "$1" "${2:-}"
                OPT_RULES="$2"
                shift 2
                ;;
            -d|--log-dir)
                require_opt_arg "$1" "${2:-}"
                OPT_LOG_DIR="$2"
                shift 2
                ;;
            -f|--log-files)
                require_opt_arg "$1" "${2:-}"
                OPT_LOG_FILES="$2"
                shift 2
                ;;
            -s|--state-dir)
                require_opt_arg "$1" "${2:-}"
                OPT_STATE_DIR="$2"
                shift 2
                ;;
            -o|--var-dir)
                require_opt_arg "$1" "${2:-}"
                OPT_VAR_DIR="$2"
                shift 2
                ;;
            --alerts-file)
                require_opt_arg "$1" "${2:-}"
                OPT_ALERTS_FILE="$2"
                shift 2
                ;;
            --events-file)
                require_opt_arg "$1" "${2:-}"
                OPT_EVENTS_FILE="$2"
                shift 2
                ;;
            --lock-file)
                require_opt_arg "$1" "${2:-}"
                OPT_LOCK_FILE="$2"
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
            --from-start)
                OPT_FROM_START="true"
                shift
                ;;
            --no-syslog)
                OPT_NO_SYSLOG="true"
                shift
                ;;
            -n|--dry-run)
                OPT_DRY_RUN="true"
                shift
                ;;
            -j|--json)
                OPT_JSON="true"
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
                die "${E_USAGE}" "Argumento posicional no esperado: '${1}'. Usa --help para ver el uso."
                ;;
        esac
    done

    if (( $# > 0 )); then
        die "${E_USAGE}" "Argumentos adicionales no esperados: '$*'."
    fi
}

# Combina defaults, configuracion en disco y flags CLI (CLI > archivo > defaults).
apply_configuration() {
    load_config_safe "$OPT_CONFIG" || exit "$?"

    if [[ -n "$OPT_VAR_DIR" ]]; then
        VAR_DIR="$OPT_VAR_DIR"
        if [[ -z "$OPT_EVENTS_FILE" ]]; then
            EVENTS_FILE="${VAR_DIR}/events.tsv"
        fi
        if [[ -z "$OPT_ALERTS_FILE" ]]; then
            ALERTS_FILE="${VAR_DIR}/alerts.log"
        fi
        if [[ -z "$OPT_STATE_DIR" ]]; then
            STATE_DIR="${VAR_DIR}/state"
        fi
        MONITOR_LOG_FILE="${VAR_DIR}/monitor.log"
    fi

    [[ -n "$OPT_RULES" ]] && RULES_FILE="$OPT_RULES"
    [[ -n "$OPT_STATE_DIR" ]] && STATE_DIR="$OPT_STATE_DIR"
    [[ -n "$OPT_ALERTS_FILE" ]] && ALERTS_FILE="$OPT_ALERTS_FILE"
    [[ -n "$OPT_EVENTS_FILE" ]] && EVENTS_FILE="$OPT_EVENTS_FILE"
    [[ -n "$OPT_LOCK_FILE" ]] && LOCK_FILE="$OPT_LOCK_FILE"
    [[ -n "$OPT_COOLDOWN" ]] && ALERT_COOLDOWN_SECONDS="$OPT_COOLDOWN"
    [[ -n "$OPT_MIN_SEVERITY" ]] && ALERT_MIN_SEVERITY="${OPT_MIN_SEVERITY^^}"

    if [[ -n "$OPT_LOG_DIR" ]]; then
        LOG_DIR="$OPT_LOG_DIR"
    fi
    if [[ -n "$OPT_LOG_FILES" ]]; then
        LOG_FILES="$OPT_LOG_FILES"
        if [[ -z "$OPT_LOG_DIR" ]]; then
            LOG_DIR=""
        fi
    fi

    if [[ "$OPT_NO_SYSLOG" == "true" ]]; then
        SYSLOG_ENABLED="false"
    fi

    if [[ "$RULES_FILE" != /* ]]; then
        RULES_FILE="${PROJECT_ROOT}/${RULES_FILE}"
    fi

    DLM_LOG_LEVEL="$LOG_LEVEL"
    if [[ "$OPT_VERBOSE" == "true" ]]; then
        DLM_LOG_LEVEL="DEBUG"
    fi
    DLM_QUIET="$OPT_QUIET"
    DLM_LOG_FILE="$MONITOR_LOG_FILE"
}

# Busca el directorio existente mas cercano hacia arriba para validar espacio en disco.
resolve_existing_parent() {
    local target="$1"
    while [[ -n "$target" && "$target" != "/" && ! -d "$target" ]]; do
        target="$(dirname -- "$target")"
    done
    if [[ -d "$target" ]]; then
        printf '%s\n' "$target"
    else
        printf '%s\n' "/tmp"
    fi
}

# Valida dependencias, parametros numericos, reglas, directorios y espacio libre.
validate_environment() {
    require_commands awk sed grep stat tail date mktemp df cksum || exit "$?"

    validate_rules_file "$RULES_FILE" || exit "$?"
    validate_non_negative_int "$MIN_DISK_FREE_MB" "MIN_DISK_FREE_MB" || exit "$?"
    validate_non_negative_int "$ALERT_COOLDOWN_SECONDS" "ALERT_COOLDOWN_SECONDS" || exit "$?"
    validate_severity "$ALERT_MIN_SEVERITY" || exit "$?"

    local disk_check_dir
    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        disk_check_dir="$(resolve_existing_parent "$VAR_DIR")"
        if [[ -d "$STATE_DIR" && ! -w "$STATE_DIR" ]]; then
            log_warn "STATE_DIR existe sin permiso de escritura (permitido en modo simulacion): ${STATE_DIR}"
        fi
    else
        validate_dir_writable "$VAR_DIR" "true" || exit "$?"
        validate_dir_writable "$STATE_DIR" "true" || exit "$?"
        validate_dir_writable "$(dirname -- "$EVENTS_FILE")" "true" || exit "$?"
        validate_dir_writable "$(dirname -- "$ALERTS_FILE")" "true" || exit "$?"
        disk_check_dir="$VAR_DIR"
    fi

    local lock_dir
    lock_dir="$(dirname -- "$LOCK_FILE")"
    if [[ ! -d "$lock_dir" ]]; then
        validate_dir_writable "$lock_dir" "true" || exit "$?"
    fi

    validate_disk_space "$disk_check_dir" "$MIN_DISK_FREE_MB" || exit "$?"
}

# Resuelve la lista final de archivos de log legibles en el array global LOG_TARGETS.
declare -a LOG_TARGETS=()

collect_log_targets() {
    local -a candidates=()
    local item trimmed

    if [[ -n "$LOG_DIR" ]]; then
        if [[ ! -d "$LOG_DIR" ]]; then
            die "${E_IO}" "El directorio de logs no existe: ${LOG_DIR}"
        fi
        local prev_nullglob=0
        if shopt -q nullglob; then
            prev_nullglob=1
        fi
        shopt -s nullglob
        local -a globbed=("${LOG_DIR}"/*.log)
        if (( prev_nullglob == 0 )); then
            shopt -u nullglob
        fi

        if (( ${#globbed[@]} == 0 )); then
            die "${E_IO}" "No se encontraron archivos *.log en el directorio: ${LOG_DIR}"
        fi

        local f
        for f in "${globbed[@]}"; do
            candidates+=("$f")
        done
    else
        local -a raw_list=()
        IFS=',' read -r -a raw_list <<< "$LOG_FILES"
        for item in "${raw_list[@]}"; do
            trimmed="${item#"${item%%[![:space:]]*}"}"
            trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
            if [[ -n "$trimmed" ]]; then
                candidates+=("$trimmed")
            fi
        done
    fi

    LOG_TARGETS=()
    for item in "${candidates[@]}"; do
        if [[ -f "$item" && -r "$item" ]]; then
            LOG_TARGETS+=("$item")
        else
            log_warn "Archivo de log inexistente o sin permiso de lectura; se omite: ${item}"
        fi
    done

    if (( ${#LOG_TARGETS[@]} == 0 )); then
        die "${E_IO}" "Ningun archivo de log objetivo esta disponible para lectura."
    fi
}

# Arrays paralelos para reglas cargadas en memoria.
declare -a RULE_IDS=()
declare -a RULE_SEVERITIES=()
declare -a RULE_THRESHOLDS=()
declare -a RULE_GLOBS=()
declare -a RULE_MODES=()
declare -a RULE_REGEXES=()
declare -a RULE_DESCS=()

# Carga todas las reglas activas desde RULES_FILE usando parse_rule_line.
load_rules() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]]; then
            continue
        fi
        parse_rule_line "$line" || die "${E_CONFIG}" "Error al analizar regla en ${RULES_FILE}."
        RULE_IDS+=("$DLM_RULE_ID")
        RULE_SEVERITIES+=("$DLM_RULE_SEVERITY")
        RULE_THRESHOLDS+=("$DLM_RULE_THRESHOLD")
        RULE_GLOBS+=("$DLM_RULE_SOURCE_GLOB")
        RULE_MODES+=("$DLM_RULE_EXTRACT_MODE")
        RULE_REGEXES+=("$DLM_RULE_REGEX")
        RULE_DESCS+=("$DLM_RULE_DESCRIPTION")
    done < "$RULES_FILE"

    log_debug "Reglas cargadas: ${#RULE_IDS[@]} desde ${RULES_FILE}"
}

# Escribe un incidente en EVENTS_FILE asegurando la cabecera TSV si el archivo es nuevo.
append_event_tsv() {
    local ts="$1"
    local sev="$2"
    local rule_id="$3"
    local src="$4"
    local ent="$5"
    local cnt="$6"
    local desc="$7"
    local sample="$8"

    if [[ ! -s "$EVENTS_FILE" ]]; then
        printf 'timestamp\tseverity\trule_id\tsource\tentity\tcount\tdescription\tsample\n' > "$EVENTS_FILE"
    fi

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$(sanitize_field "$ts")" \
        "$(sanitize_field "$sev")" \
        "$(sanitize_field "$rule_id")" \
        "$(sanitize_field "$src")" \
        "$(sanitize_field "$ent")" \
        "$(sanitize_field "$cnt")" \
        "$(sanitize_field "$desc")" \
        "$(sanitize_field "$sample")" >> "$EVENTS_FILE"
}

# Extrae un valor entero de un campo JSON simple generado por log_alert.sh.
extract_json_int() {
    local json_text="$1"
    local key="$2"
    local val
    val="$(printf '%s' "$json_text" | sed -n "s/.*\"${key}\":[[:space:]]*\([0-9][0-9]*\).*/\1/p")"
    printf '%s\n' "${val:-0}"
}

# Imprime el resumen de ejecucion en formato JSON o texto legible.
print_summary() {
    local run_ts="$1"
    local files_scanned="$2"
    local bytes_processed="$3"
    local events_total="$4"
    local cnt_crit="$5"
    local cnt_high="$6"
    local cnt_med="$7"
    local cnt_low="$8"
    local alerts_dispatched="$9"
    local alerts_suppressed="${10}"

    local dry_json="false"
    if [[ "$OPT_DRY_RUN" == "true" ]]; then
        dry_json="true"
    fi

    if [[ "$OPT_JSON" == "true" ]]; then
        printf '{"timestamp":"%s","files_scanned":%d,"bytes_processed":%d,"events_total":%d,"by_severity":{"CRITICAL":%d,"HIGH":%d,"MEDIUM":%d,"LOW":%d},"alerts_dispatched":%d,"alerts_suppressed_cooldown":%d,"dry_run":%s}\n' \
            "$(json_escape "$run_ts")" \
            "$files_scanned" \
            "$bytes_processed" \
            "$events_total" \
            "$cnt_crit" \
            "$cnt_high" \
            "$cnt_med" \
            "$cnt_low" \
            "$alerts_dispatched" \
            "$alerts_suppressed" \
            "$dry_json"
        return "${E_OK}"
    fi

    if [[ "$OPT_QUIET" == "true" ]]; then
        return "${E_OK}"
    fi

    cat <<EOF
Resumen de escaneo (${run_ts})
  Modo simulacion         : ${OPT_DRY_RUN}
  Archivos analizados     : ${files_scanned}
  Bytes procesados        : ${bytes_processed}
  Eventos detectados      : ${events_total}
    CRITICAL              : ${cnt_crit}
    HIGH                  : ${cnt_high}
    MEDIUM                : ${cnt_med}
    LOW                   : ${cnt_low}
  Alertas enviadas        : ${alerts_dispatched}
  Suprimidas por cooldown : ${alerts_suppressed}
EOF
}

main() {
    setup_traps
    parse_args "$@"
    apply_configuration
    validate_environment

    acquire_lock "$LOCK_FILE" || exit "$?"
    collect_log_targets
    load_rules

    local run_ts
    run_ts="$(dlm_timestamp)"

    local files_scanned=0
    local bytes_processed=0
    local events_total=0
    local alerts_dispatched=0
    local alerts_suppressed=0

    declare -A severity_counts=(
        [CRITICAL]=0
        [HIGH]=0
        [MEDIUM]=0
        [LOW]=0
    )

    local alerts_batch_file=""
    make_temp_file "dlm_alerts_batch" alerts_batch_file || exit "${E_IO}"

    local log_file base_name chunk_file chunk_bytes i
    local det_sev det_rule det_src det_ent det_cnt det_desc det_sample det_ts

    for log_file in "${LOG_TARGETS[@]}"; do
        chunk_file=""
        make_temp_file "dlm_chunk" chunk_file || exit "${E_IO}"

        read_incremental_chunk "$log_file" "$STATE_DIR" "$chunk_file" "$OPT_FROM_START" "$OPT_DRY_RUN" || exit "$?"
        files_scanned=$(( files_scanned + 1 ))

        chunk_bytes="$(get_file_size "$chunk_file")"
        bytes_processed=$(( bytes_processed + chunk_bytes ))

        if (( chunk_bytes == 0 )); then
            log_debug "Sin bytes nuevos en ${log_file}."
            continue
        fi

        base_name="$(basename -- "$log_file")"
        log_debug "Analizando ${chunk_bytes} bytes nuevos de ${log_file}."

        for (( i = 0; i < ${#RULE_IDS[@]}; i++ )); do
            if ! source_matches_glob "$base_name" "${RULE_GLOBS[$i]}"; then
                continue
            fi

            while IFS='|' read -r det_sev det_rule det_src det_ent det_cnt det_desc det_sample; do
                if [[ -z "$det_sev" || -z "$det_rule" ]]; then
                    continue
                fi

                if [[ -n "${severity_counts[$det_sev]+x}" ]]; then
                    severity_counts["$det_sev"]=$(( severity_counts["$det_sev"] + 1 ))
                fi
                events_total=$(( events_total + 1 ))
                det_ts="$(dlm_timestamp)"

                if [[ "$OPT_DRY_RUN" != "true" ]]; then
                    append_event_tsv "$det_ts" "$det_sev" "$det_rule" "$det_src" "$det_ent" "$det_cnt" "$det_desc" "$det_sample"
                fi

                printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
                    "$(sanitize_field "$det_ts")" \
                    "$(sanitize_field "$det_sev")" \
                    "$(sanitize_field "$det_rule")" \
                    "$(sanitize_field "$det_src")" \
                    "$(sanitize_field "$det_ent")" \
                    "$(sanitize_field "$det_cnt")" \
                    "$(sanitize_field "$det_desc")" \
                    "$(sanitize_field "$det_sample")" >> "$alerts_batch_file"
            done < <(match_rule_on_chunk \
                "$chunk_file" \
                "$base_name" \
                "${RULE_IDS[$i]}" \
                "${RULE_SEVERITIES[$i]}" \
                "${RULE_THRESHOLDS[$i]}" \
                "${RULE_MODES[$i]}" \
                "${RULE_REGEXES[$i]}" \
                "${RULE_DESCS[$i]}")
        done
    done

    if [[ -s "$alerts_batch_file" ]]; then
        local alert_script="${SCRIPT_DIR}/log_alert.sh"
        local -a alert_args=(
            "--config" "$OPT_CONFIG"
            "--state-dir" "$STATE_DIR"
            "--alerts-file" "$ALERTS_FILE"
            "--cooldown" "$ALERT_COOLDOWN_SECONDS"
            "--min-severity" "$ALERT_MIN_SEVERITY"
            "--summary-json"
        )

        if [[ "$SYSLOG_ENABLED" != "true" ]]; then
            alert_args+=("--no-syslog")
        fi
        if [[ "$OPT_DRY_RUN" == "true" ]]; then
            alert_args+=("--dry-run")
        fi
        if [[ "$OPT_VERBOSE" == "true" ]]; then
            alert_args+=("--verbose")
        fi
        if [[ "$OPT_QUIET" == "true" ]]; then
            alert_args+=("--quiet")
        fi

        local alert_json=""
        if [[ -x "$alert_script" ]]; then
            alert_json="$(cat -- "$alerts_batch_file" | "$alert_script" "${alert_args[@]}")"
        elif [[ -r "$alert_script" ]]; then
            alert_json="$(cat -- "$alerts_batch_file" | bash "$alert_script" "${alert_args[@]}")"
        else
            die "${E_IO}" "No se encontro el despachador de alertas: ${alert_script}"
        fi

        alerts_dispatched="$(extract_json_int "$alert_json" "dispatched")"
        alerts_suppressed="$(extract_json_int "$alert_json" "skipped_cooldown")"
    fi

    print_summary \
        "$run_ts" \
        "$files_scanned" \
        "$bytes_processed" \
        "$events_total" \
        "${severity_counts[CRITICAL]}" \
        "${severity_counts[HIGH]}" \
        "${severity_counts[MEDIUM]}" \
        "${severity_counts[LOW]}" \
        "$alerts_dispatched" \
        "$alerts_suppressed"
}

main "$@"
