# shellcheck shell=bash
# Libreria de validacion de dependencias, parametros, configuracion y reglas.

[[ -n "${_DLM_VALIDATORS_LOADED:-}" ]] && return 0
readonly _DLM_VALIDATORS_LOADED=1

if [[ -z "${_DLM_COMMON_LOADED:-}" ]]; then
    # shellcheck source=lib/common.sh
    source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
fi

# Claves permitidas en monitor.conf
declare -Ar DLM_ALLOWED_CONFIG_KEYS=(
    [LOG_FILES]=1
    [LOG_DIR]=1
    [RULES_FILE]=1
    [STATE_DIR]=1
    [VAR_DIR]=1
    [REPORT_DIR]=1
    [MONITOR_LOG_FILE]=1
    [ALERTS_FILE]=1
    [EVENTS_FILE]=1
    [LOCK_FILE]=1
    [MIN_DISK_FREE_MB]=1
    [ALERT_MIN_SEVERITY]=1
    [ALERT_COOLDOWN_SECONDS]=1
    [LOG_LEVEL]=1
    [SYSLOG_ENABLED]=1
    [EMAIL_ENABLED]=1
    [EMAIL_TO]=1
    [WEBHOOK_URL]=1
)

# Variables pobladas por parse_rule_line para consumo de validacion y analisis
DLM_RULE_ID=""
DLM_RULE_SEVERITY=""
DLM_RULE_THRESHOLD=""
DLM_RULE_SOURCE_GLOB=""
DLM_RULE_EXTRACT_MODE=""
DLM_RULE_REGEX=""
DLM_RULE_DESCRIPTION=""

# Verifica que todos los comandos indicados esten disponibles en PATH.
require_commands() {
    local -a required=("$@")
    local -a missing=()
    local cmd

    for cmd in "${required[@]}"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing+=("$cmd")
        fi
    done

    if (( ${#missing[@]} > 0 )); then
        log_error "Faltan comandos obligatorios en el sistema: ${missing[*]}"
        return "${E_DEPS}"
    fi

    return "${E_OK}"
}

# Valida que un valor sea un numero entero positivo (>= 1).
validate_positive_int() {
    local value="${1:-}"
    local field_name="${2:-valor}"

    if [[ ! "$value" =~ ^[1-9][0-9]*$ ]]; then
        log_error "El campo '${field_name}' requiere un entero positivo (>= 1). Valor recibido: '${value}'."
        return "${E_CONFIG}"
    fi

    return "${E_OK}"
}

# Valida que un valor sea un numero entero no negativo (>= 0).
validate_non_negative_int() {
    local value="${1:-}"
    local field_name="${2:-valor}"

    if [[ ! "$value" =~ ^[0-9]+$ ]]; then
        log_error "El campo '${field_name}' requiere un entero no negativo (>= 0). Valor recibido: '${value}'."
        return "${E_CONFIG}"
    fi

    return "${E_OK}"
}

# Valida que el nivel de severidad corresponda a los valores admitidos.
validate_severity() {
    local level="${1:-}"

    case "$level" in
        CRITICAL|HIGH|MEDIUM|LOW)
            return "${E_OK}"
            ;;
        *)
            log_error "Severidad invalida: '${level}'. Valores permitidos: CRITICAL, HIGH, MEDIUM, LOW."
            return "${E_CONFIG}"
            ;;
    esac
}

# Verifica que un archivo exista, sea regular (o enlace a archivo) y tenga permiso de lectura.
validate_file_readable() {
    local file_path="${1:-}"
    local label="${2:-archivo}"

    if [[ -z "$file_path" ]]; then
        log_error "Ruta vacia para ${label}."
        return "${E_USAGE}"
    fi

    if [[ ! -e "$file_path" ]]; then
        log_error "No existe ${label}: ${file_path}"
        return "${E_IO}"
    fi

    if [[ ! -f "$file_path" ]]; then
        log_error "La ruta de ${label} no es un archivo regular: ${file_path}"
        return "${E_IO}"
    fi

    if [[ ! -r "$file_path" ]]; then
        log_error "Sin permiso de lectura para ${label}: ${file_path}"
        return "${E_PERM}"
    fi

    return "${E_OK}"
}

# Verifica que un directorio exista y tenga permiso de escritura; lo crea si se solicita.
validate_dir_writable() {
    local dir_path="${1:-}"
    local create_if_missing="${2:-false}"

    if [[ -z "$dir_path" ]]; then
        log_error "Ruta de directorio vacia."
        return "${E_USAGE}"
    fi

    if [[ ! -e "$dir_path" && "$create_if_missing" == "true" ]]; then
        if ! mkdir -p -- "$dir_path" 2>/dev/null; then
            log_error "No se pudo crear el directorio: ${dir_path}"
            return "${E_PERM}"
        fi
    fi

    if [[ ! -d "$dir_path" ]]; then
        log_error "El directorio no existe o no es valido: ${dir_path}"
        return "${E_IO}"
    fi

    if [[ ! -w "$dir_path" ]]; then
        log_error "Sin permiso de escritura en el directorio: ${dir_path}"
        return "${E_PERM}"
    fi

    return "${E_OK}"
}

# Comprueba que el sistema de archivos del directorio tenga al menos min_mb MB libres.
validate_disk_space() {
    local dir_path="${1:-}"
    local min_mb="${2:-0}"

    validate_non_negative_int "$min_mb" "MIN_DISK_FREE_MB" || return "${E_CONFIG}"

    if [[ ! -d "$dir_path" ]]; then
        log_error "No se puede verificar espacio en disco; directorio inexistente: ${dir_path}"
        return "${E_IO}"
    fi

    local avail_mb
    avail_mb="$(df -Pm -- "$dir_path" 2>/dev/null | awk 'NR==2 {print $4}')"

    if [[ ! "$avail_mb" =~ ^[0-9]+$ ]]; then
        log_error "No se pudo obtener el espacio libre en disco para: ${dir_path}"
        return "${E_IO}"
    fi

    if (( avail_mb < min_mb )); then
        log_error "Espacio libre insuficiente en ${dir_path}: ${avail_mb} MB disponibles, minimo requerido ${min_mb} MB."
        return "${E_IO}"
    fi

    return "${E_OK}"
}

# Valida sintaxis y seguridad basica de un archivo de configuracion CLAVE=valor.
validate_config_file() {
    local conf_path="${1:-}"
    validate_file_readable "$conf_path" "archivo de configuracion" || return "$?"

    local line_num=0
    local errors=0
    local line key raw_val
    local dangerous_re='(`|\$\(|<\(|>\()'

    while IFS= read -r line || [[ -n "$line" ]]; do
        line_num=$(( line_num + 1 ))
        line="${line%$'\r'}"

        if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]]; then
            continue
        fi

        if [[ ! "$line" =~ ^[[:space:]]*[A-Z][A-Z0-9_]*=.*$ ]]; then
            log_error "Sintaxis invalida en ${conf_path} (linea ${line_num}): '${line}'."
            errors=$(( errors + 1 ))
            continue
        fi

        key="${line%%=*}"
        raw_val="${line#*=}"

        # Quitar espacios alrededor de clave y valor
        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        raw_val="${raw_val#"${raw_val%%[![:space:]]*}"}"
        raw_val="${raw_val%"${raw_val##*[![:space:]]}"}"

        # Rechazar sustitucion de comandos o procesos
        if [[ "$raw_val" =~ $dangerous_re ]]; then
            log_error "Expresion no permitida en ${conf_path} (linea ${line_num}, clave ${key})."
            errors=$(( errors + 1 ))
            continue
        fi

        # Validar comillas balanceadas si envuelven el valor
        if [[ "$raw_val" == \"* && "$raw_val" != *\" ]]; then
            log_error "Comillas dobles sin cerrar en ${conf_path} (linea ${line_num}, clave ${key})."
            errors=$(( errors + 1 ))
            continue
        fi
        if [[ "$raw_val" == \'* && "$raw_val" != *\' ]]; then
            log_error "Comillas simples sin cerrar en ${conf_path} (linea ${line_num}, clave ${key})."
            errors=$(( errors + 1 ))
            continue
        fi
    done < "$conf_path"

    if (( errors > 0 )); then
        return "${E_CONFIG}"
    fi

    return "${E_OK}"
}

# Valida y carga pares CLAVE=valor permitidos de monitor.conf sin ejecutar codigo.
load_config_safe() {
    local conf_path="${1:-}"
    validate_config_file "$conf_path" || return "$?"

    local line key val
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"

        if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]]; then
            continue
        fi

        key="${line%%=*}"
        val="${line#*=}"

        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%"${val##*[![:space:]]}"}"

        if [[ ${#val} -ge 2 ]]; then
            if [[ "${val:0:1}" == '"' && "${val: -1}" == '"' ]]; then
                val="${val:1:${#val}-2}"
            elif [[ "${val:0:1}" == "'" && "${val: -1}" == "'" ]]; then
                val="${val:1:${#val}-2}"
            fi
        fi

        if [[ -z "${DLM_ALLOWED_CONFIG_KEYS[$key]+x}" ]]; then
            log_warn "Clave no reconocida ignorada en ${conf_path}: ${key}"
            continue
        fi

        printf -v "$key" '%s' "$val"
    done < "$conf_path"

    # Validar tipos de parametros cargados
    if [[ -n "${MIN_DISK_FREE_MB:-}" ]]; then
        validate_non_negative_int "$MIN_DISK_FREE_MB" "MIN_DISK_FREE_MB" || return "${E_CONFIG}"
    fi

    if [[ -n "${ALERT_COOLDOWN_SECONDS:-}" ]]; then
        validate_non_negative_int "$ALERT_COOLDOWN_SECONDS" "ALERT_COOLDOWN_SECONDS" || return "${E_CONFIG}"
    fi

    if [[ -n "${ALERT_MIN_SEVERITY:-}" ]]; then
        validate_severity "$ALERT_MIN_SEVERITY" || return "${E_CONFIG}"
    fi

    if [[ -n "${LOG_LEVEL:-}" ]]; then
        case "${LOG_LEVEL^^}" in
            DEBUG|INFO|WARN|ERROR|CRITICAL)
                LOG_LEVEL="${LOG_LEVEL^^}"
                ;;
            *)
                log_error "LOG_LEVEL invalido en ${conf_path}: '${LOG_LEVEL}'."
                return "${E_CONFIG}"
                ;;
        esac
    fi

    if [[ -n "${SYSLOG_ENABLED:-}" && "$SYSLOG_ENABLED" != "true" && "$SYSLOG_ENABLED" != "false" ]]; then
        log_error "SYSLOG_ENABLED debe ser 'true' o 'false'. Valor recibido: '${SYSLOG_ENABLED}'."
        return "${E_CONFIG}"
    fi

    if [[ -n "${EMAIL_ENABLED:-}" && "$EMAIL_ENABLED" != "true" && "$EMAIL_ENABLED" != "false" ]]; then
        log_error "EMAIL_ENABLED debe ser 'true' o 'false'. Valor recibido: '${EMAIL_ENABLED}'."
        return "${E_CONFIG}"
    fi

    return "${E_OK}"
}

# Divide una linea de rules.conf en 7 campos respetando pipes dentro de grupos regex (...).
parse_rule_line() {
    local line="${1:-}"
    local -a fields=()
    local current=""
    local char=""
    local prev_escaped=0
    local paren_depth=0
    local in_bracket=0
    local i len=${#line}

    for (( i = 0; i < len; i++ )); do
        char="${line:i:1}"

        if (( prev_escaped )); then
            current+="$char"
            prev_escaped=0
            continue
        fi

        if [[ "$char" == "\\" ]]; then
            current+="$char"
            prev_escaped=1
            continue
        fi

        if [[ "$char" == '[' && in_bracket -eq 0 ]]; then
            in_bracket=1
            current+="$char"
            continue
        elif [[ "$char" == ']' && in_bracket -eq 1 ]]; then
            in_bracket=0
            current+="$char"
            continue
        fi

        if (( in_bracket )); then
            current+="$char"
            continue
        fi

        if [[ "$char" == '(' ]]; then
            paren_depth=$(( paren_depth + 1 ))
            current+="$char"
        elif [[ "$char" == ')' ]]; then
            if (( paren_depth > 0 )); then
                paren_depth=$(( paren_depth - 1 ))
            fi
            current+="$char"
        elif [[ "$char" == '|' && paren_depth -eq 0 ]]; then
            fields+=("$current")
            current=""
        else
            current+="$char"
        fi
    done
    fields+=("$current")

    if (( ${#fields[@]} != 7 )); then
        return "${E_CONFIG}"
    fi

    DLM_RULE_ID="${fields[0]}"
    DLM_RULE_SEVERITY="${fields[1]}"
    DLM_RULE_THRESHOLD="${fields[2]}"
    DLM_RULE_SOURCE_GLOB="${fields[3]}"
    DLM_RULE_EXTRACT_MODE="${fields[4]}"
    DLM_RULE_REGEX="${fields[5]}"
    DLM_RULE_DESCRIPTION="${fields[6]}"
    return "${E_OK}"
}

# Valida la estructura, campos y expresiones regulares del archivo de reglas.
validate_rules_file() {
    local rules_path="${1:-}"
    validate_file_readable "$rules_path" "archivo de reglas" || return "$?"

    local line_num=0
    local valid_rules=0
    local errors=0
    local line rc
    local -A seen_ids=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        line_num=$(( line_num + 1 ))
        line="${line%$'\r'}"

        if [[ "$line" =~ ^[[:space:]]*$ || "$line" =~ ^[[:space:]]*# ]]; then
            continue
        fi

        if ! parse_rule_line "$line"; then
            log_error "Linea ${line_num} de ${rules_path}: se esperaban exactamente 7 campos separados por '|'."
            errors=$(( errors + 1 ))
            continue
        fi

        if [[ ! "$DLM_RULE_ID" =~ ^[A-Z0-9_]+$ ]]; then
            log_error "Linea ${line_num} de ${rules_path}: RULE_ID invalido '${DLM_RULE_ID}'."
            errors=$(( errors + 1 ))
            continue
        fi

        if [[ -n "${seen_ids[$DLM_RULE_ID]+x}" ]]; then
            log_error "Linea ${line_num} de ${rules_path}: RULE_ID duplicado '${DLM_RULE_ID}'."
            errors=$(( errors + 1 ))
            continue
        fi
        seen_ids["$DLM_RULE_ID"]=1

        if ! validate_severity "$DLM_RULE_SEVERITY"; then
            log_error "Linea ${line_num} de ${rules_path}: severidad invalida en regla '${DLM_RULE_ID}'."
            errors=$(( errors + 1 ))
            continue
        fi

        if ! validate_positive_int "$DLM_RULE_THRESHOLD" "THRESHOLD"; then
            log_error "Linea ${line_num} de ${rules_path}: umbral invalido en regla '${DLM_RULE_ID}'."
            errors=$(( errors + 1 ))
            continue
        fi

        if [[ -z "$DLM_RULE_SOURCE_GLOB" ]]; then
            log_error "Linea ${line_num} de ${rules_path}: SOURCE_GLOB vacio en regla '${DLM_RULE_ID}'."
            errors=$(( errors + 1 ))
            continue
        fi

        case "$DLM_RULE_EXTRACT_MODE" in
            ip|user|unit|status|none)
                ;;
            *)
                log_error "Linea ${line_num} de ${rules_path}: EXTRACT_MODE invalido '${DLM_RULE_EXTRACT_MODE}' en regla '${DLM_RULE_ID}'."
                errors=$(( errors + 1 ))
                continue
                ;;
        esac

        if [[ -z "$DLM_RULE_REGEX" ]]; then
            log_error "Linea ${line_num} de ${rules_path}: REGEX vacia en regla '${DLM_RULE_ID}'."
            errors=$(( errors + 1 ))
            continue
        fi

        rc=0
        printf '' | grep -E -- "$DLM_RULE_REGEX" >/dev/null 2>&1 || rc=$?
        if (( rc == 2 )); then
            log_error "Linea ${line_num} de ${rules_path}: REGEX invalida en regla '${DLM_RULE_ID}': '${DLM_RULE_REGEX}'."
            errors=$(( errors + 1 ))
            continue
        fi

        if [[ -z "$DLM_RULE_DESCRIPTION" ]]; then
            log_error "Linea ${line_num} de ${rules_path}: DESCRIPTION vacia en regla '${DLM_RULE_ID}'."
            errors=$(( errors + 1 ))
            continue
        fi

        valid_rules=$(( valid_rules + 1 ))
    done < "$rules_path"

    if (( errors > 0 )); then
        return "${E_CONFIG}"
    fi

    if (( valid_rules == 0 )); then
        log_error "El archivo de reglas no contiene ninguna regla activa: ${rules_path}"
        return "${E_CONFIG}"
    fi

    return "${E_OK}"
}
