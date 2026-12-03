# shellcheck shell=bash
# Libreria base de utilidades, registro, archivos temporales y bloqueo exclusivo.

[[ -n "${_DLM_COMMON_LOADED:-}" ]] && return 0
readonly _DLM_COMMON_LOADED=1

# Version actual del sistema debian-log-monitor
# shellcheck disable=SC2034
readonly DLM_VERSION="1.0.0"

# Codigos de salida semanticos
readonly E_OK=0
readonly E_USAGE=2
# shellcheck disable=SC2034
readonly E_DEPS=3
# shellcheck disable=SC2034
readonly E_CONFIG=4
readonly E_PERM=5
readonly E_LOCK=6
readonly E_IO=7
readonly E_RUNTIME=10

# Configuracion por defecto de registro
DLM_LOG_LEVEL="${DLM_LOG_LEVEL:-INFO}"
DLM_LOG_FILE="${DLM_LOG_FILE:-}"
DLM_QUIET="${DLM_QUIET:-false}"

# Mapa de niveles de registro
declare -Ar DLM_LOG_LEVELS=(
    [DEBUG]=10
    [INFO]=20
    [WARN]=30
    [ERROR]=40
    [CRITICAL]=50
)

# Mapa de severidades de alertas
declare -Ar DLM_SEVERITY_LEVELS=(
    [LOW]=10
    [MEDIUM]=20
    [HIGH]=30
    [CRITICAL]=40
)

# Estado interno para temporales y bloqueos
declare -a DLM_TEMP_FILES=()
DLM_ACTIVE_LOCK=""
DLM_ACTIVE_LOCK_MODE=""
DLM_LOCK_FD=""

# Devuelve la fecha y hora actual en formato ISO-8601.
dlm_timestamp() {
    date '+%Y-%m-%dT%H:%M:%S%z'
}

# Devuelve el tiempo actual en segundos desde la epoca Unix.
dlm_epoch() {
    date '+%s'
}

# Convierte un nombre de nivel de registro a su valor numerico.
dlm_level_num() {
    local level="${1:-INFO}"
    level="${level^^}"
    if [[ -n "${DLM_LOG_LEVELS[$level]+x}" ]]; then
        printf '%s\n' "${DLM_LOG_LEVELS[$level]}"
    else
        printf '%s\n' "20"
    fi
}

# Convierte un nombre de severidad de alerta a su valor numerico.
dlm_severity_num() {
    local severity="${1:-LOW}"
    severity="${severity^^}"
    if [[ -n "${DLM_SEVERITY_LEVELS[$severity]+x}" ]]; then
        printf '%s\n' "${DLM_SEVERITY_LEVELS[$severity]}"
    else
        printf '%s\n' "0"
    fi
}

# Registra un mensaje en stderr y en DLM_LOG_FILE segun el nivel configurado.
dlm_log() {
    local level="${1:-INFO}"
    shift || true
    level="${level^^}"

    local message="$*"
    local msg_num current_num ts formatted
    msg_num="$(dlm_level_num "$level")"
    current_num="$(dlm_level_num "$DLM_LOG_LEVEL")"
    ts="$(dlm_timestamp)"
    formatted="[${ts}] [${level}] ${message}"

    if (( msg_num >= 40 )) || { (( msg_num >= current_num )) && [[ "$DLM_QUIET" != "true" ]]; }; then
        printf '%s\n' "$formatted" >&2
    fi

    if [[ -n "$DLM_LOG_FILE" ]] && (( msg_num >= current_num || msg_num >= 40 )); then
        local log_dir
        log_dir="$(dirname "$DLM_LOG_FILE")"
        if [[ ( -e "$DLM_LOG_FILE" && -w "$DLM_LOG_FILE" ) || ( ! -e "$DLM_LOG_FILE" && -d "$log_dir" && -w "$log_dir" ) ]]; then
            printf '%s\n' "$formatted" >> "$DLM_LOG_FILE"
        fi
    fi
}

# Atajos de registro por nivel.
log_debug() {
    dlm_log "DEBUG" "$*"
}

log_info() {
    dlm_log "INFO" "$*"
}

log_warn() {
    dlm_log "WARN" "$*"
}

log_error() {
    dlm_log "ERROR" "$*"
}

log_critical() {
    dlm_log "CRITICAL" "$*"
}

# Registra un error fatal y finaliza con el codigo indicado.
die() {
    local code="${1:-$E_RUNTIME}"
    shift || true
    log_error "$*"
    exit "$code"
}

# Registra una ruta temporal para eliminarla al terminar la ejecucion.
register_temp_file() {
    local path="${1:-}"
    if [[ -n "$path" ]]; then
        DLM_TEMP_FILES+=("$path")
    fi
}

# Crea un archivo temporal con mktemp, lo registra y devuelve su ruta.
# Si se pasa un segundo argumento, asigna la ruta a esa variable en el shell actual.
make_temp_file() {
    local prefix="${1:-dlm}"
    local target_var="${2:-}"
    local tmp_path

    tmp_path="$(mktemp "/tmp/${prefix}.XXXXXX")" || return "${E_IO}"
    register_temp_file "$tmp_path"

    if [[ -n "$target_var" ]]; then
        printf -v "$target_var" '%s' "$tmp_path"
    else
        printf '%s\n' "$tmp_path"
    fi
}

# Libera el bloqueo exclusivo activo de forma segura e idempotente.
release_lock() {
    if [[ -z "${DLM_ACTIVE_LOCK:-}" ]]; then
        return "${E_OK}"
    fi

    if [[ "${DLM_ACTIVE_LOCK_MODE:-}" == "flock" ]]; then
        if [[ -n "${DLM_LOCK_FD:-}" ]]; then
            flock -u "${DLM_LOCK_FD}" 2>/dev/null || true
            exec {DLM_LOCK_FD}>&- 2>/dev/null || true
        fi
        DLM_LOCK_FD=""
    elif [[ "${DLM_ACTIVE_LOCK_MODE:-}" == "mkdir" ]]; then
        rm -f -- "${DLM_ACTIVE_LOCK}/pid" 2>/dev/null || true
        rmdir -- "${DLM_ACTIVE_LOCK}" 2>/dev/null || true
    fi

    DLM_ACTIVE_LOCK=""
    DLM_ACTIVE_LOCK_MODE=""
    return "${E_OK}"
}

# Elimina los archivos temporales registrados y libera el bloqueo activo.
dlm_cleanup() {
    local tmp_file
    for tmp_file in "${DLM_TEMP_FILES[@]}"; do
        if [[ -n "$tmp_file" && -e "$tmp_file" ]]; then
            rm -f -- "$tmp_file" 2>/dev/null || true
        fi
    done
    DLM_TEMP_FILES=()
    release_lock
}

# Registra informacion de contexto cuando falla un comando bajo trap ERR.
dlm_on_error() {
    local line_no="${1:-0}"
    local cmd="${2:-desconocido}"
    local exit_code="${3:-1}"
    local func_name="${FUNCNAME[1]:-main}"
    log_error "Fallo en funcion '${func_name}' (linea ${line_no}): comando '${cmd}' termino con codigo ${exit_code}."
}

# Configura los traps de error, salida e interrupcion por senales.
setup_traps() {
    trap 'dlm_on_error "${LINENO}" "${BASH_COMMAND}" "$?"' ERR
    trap 'dlm_cleanup' EXIT
    trap 'log_warn "Ejecucion interrumpida por senal."; exit 130' INT TERM
}

# Adquiere un bloqueo exclusivo usando flock o respaldo atomico con mkdir.
acquire_lock() {
    local lock_path="${1:-}"
    if [[ -z "$lock_path" ]]; then
        log_error "Ruta de archivo de bloqueo vacia."
        return "${E_USAGE}"
    fi

    local lock_dir
    lock_dir="$(dirname "$lock_path")"
    if [[ ! -d "$lock_dir" || ! -w "$lock_dir" ]]; then
        log_error "Directorio de bloqueo invalido o sin permisos de escritura: ${lock_dir}"
        return "${E_PERM}"
    fi

    if command -v flock >/dev/null 2>&1; then
        local fd
        if ! exec {fd}>"$lock_path" 2>/dev/null; then
            log_error "No se pudo abrir el archivo de bloqueo: ${lock_path}"
            return "${E_IO}"
        fi
        if ! flock -n "$fd"; then
            exec {fd}>&-
            log_warn "Otra instancia mantiene el bloqueo activo: ${lock_path}"
            return "${E_LOCK}"
        fi
        printf '%s\n' "$$" >&"$fd"
        DLM_LOCK_FD="$fd"
        DLM_ACTIVE_LOCK="$lock_path"
        DLM_ACTIVE_LOCK_MODE="flock"
        return "${E_OK}"
    fi

    local lock_dir_path="${lock_path}.d"
    if mkdir "$lock_dir_path" 2>/dev/null; then
        printf '%s\n' "$$" > "${lock_dir_path}/pid" 2>/dev/null || true
        DLM_ACTIVE_LOCK="$lock_dir_path"
        DLM_ACTIVE_LOCK_MODE="mkdir"
        return "${E_OK}"
    fi

    log_warn "Otra instancia mantiene el bloqueo activo: ${lock_dir_path}"
    return "${E_LOCK}"
}

# Limpia saltos de linea, tabuladores y pipes para proteger archivos TSV y PSV.
sanitize_field() {
    local text="${1:-}"
    text="${text//$'\r'/}"
    text="${text//$'\n'/ }"
    text="${text//$'\t'/ }"
    text="${text//|/ }"
    printf '%s\n' "$text"
}

# Escapa caracteres especiales para producir cadenas JSON validas.
json_escape() {
    local text="${1:-}"
    text="${text//\\/\\\\}"
    text="${text//\"/\\\"}"
    text="${text//$'\t'/\\t}"
    text="${text//$'\r'/\\r}"
    text="${text//$'\n'/\\n}"
    printf '%s\n' "$text"
}
