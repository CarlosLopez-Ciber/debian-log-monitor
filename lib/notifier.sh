# shellcheck shell=bash
# Libreria de control de enfriamiento (cooldown) y despacho de alertas.

[[ -n "${_DLM_NOTIFIER_LOADED:-}" ]] && return 0
readonly _DLM_NOTIFIER_LOADED=1

if [[ -z "${_DLM_COMMON_LOADED:-}" ]]; then
    # shellcheck source=lib/common.sh
    source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
fi

# Estado del ultimo despacho: dispatched | skipped_severity | skipped_cooldown | dry_run
DLM_LAST_ALERT_STATUS=""

# Genera una clave segura para el archivo de cooldown de una regla y entidad.
_dlm_cooldown_key() {
    local rule_id="${1:-}"
    local entity="${2:-}"
    local safe_rule hash

    safe_rule="$(printf '%s' "$rule_id" | sed 's/[^A-Za-z0-9._-]/_/g')"
    hash="$(printf '%s|%s' "$rule_id" "$entity" | cksum | awk '{print $1}')"
    printf '%s_%s\n' "$safe_rule" "$hash"
}

# Devuelve 0 si la combinacion regla+entidad sigue en periodo de enfriamiento, 1 si puede alertar.
is_in_cooldown() {
    local state_dir="${1:-}"
    local rule_id="${2:-}"
    local entity="${3:-}"
    local cooldown_sec="${4:-0}"

    if [[ -z "$state_dir" || ! "$cooldown_sec" =~ ^[0-9]+$ ]] || (( cooldown_sec <= 0 )); then
        return 1
    fi

    local key ts_file last_ts now
    key="$(_dlm_cooldown_key "$rule_id" "$entity")"
    ts_file="${state_dir}/cooldown_${key}.ts"

    if [[ ! -r "$ts_file" ]]; then
        return 1
    fi

    IFS= read -r last_ts < "$ts_file" || return 1
    if [[ ! "$last_ts" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    now="$(dlm_epoch)"
    if (( now - last_ts < cooldown_sec )); then
        return 0
    fi

    return 1
}

# Registra atomicamente la marca de tiempo actual para el cooldown de regla+entidad.
record_cooldown() {
    local state_dir="${1:-}"
    local rule_id="${2:-}"
    local entity="${3:-}"

    if [[ -z "$state_dir" || -z "$rule_id" ]]; then
        log_error "Parametros incompletos en record_cooldown."
        return "${E_USAGE}"
    fi

    if [[ ! -d "$state_dir" ]]; then
        mkdir -p -- "$state_dir" || return "${E_PERM}"
    fi

    local key ts_file tmp_file now
    key="$(_dlm_cooldown_key "$rule_id" "$entity")"
    ts_file="${state_dir}/cooldown_${key}.ts"
    now="$(dlm_epoch)"

    tmp_file="$(mktemp "${state_dir}/.cooldown_${key}.XXXXXX")" || return "${E_IO}"
    if ! printf '%s\n' "$now" > "$tmp_file"; then
        rm -f -- "$tmp_file" 2>/dev/null || true
        return "${E_IO}"
    fi
    if ! mv -f -- "$tmp_file" "$ts_file"; then
        rm -f -- "$tmp_file" 2>/dev/null || true
        return "${E_IO}"
    fi

    return "${E_OK}"
}

# Envia una alerta al demonio syslog mediante logger si esta habilitado.
send_syslog_alert() {
    local severity="${1:-HIGH}"
    local message="${2:-}"

    if [[ "${SYSLOG_ENABLED:-true}" != "true" ]]; then
        return "${E_OK}"
    fi

    if ! command -v logger >/dev/null 2>&1; then
        log_warn "Comando 'logger' no disponible; se omite envio a syslog."
        return "${E_OK}"
    fi

    local prio
    case "${severity^^}" in
        CRITICAL) prio="crit" ;;
        HIGH)     prio="err" ;;
        MEDIUM)   prio="warning" ;;
        LOW)      prio="notice" ;;
        *)        prio="info" ;;
    esac

    if ! logger -t debian-log-monitor -p "authpriv.${prio}" -- "$message" 2>/dev/null; then
        log_warn "No se pudo registrar la alerta en syslog (facility authpriv.${prio})."
    fi

    return "${E_OK}"
}

# Agrega una alerta estructurada a la bandeja local de alertas.
append_alert_inbox() {
    local alerts_file="${1:-}"
    local timestamp="${2:-}"
    local severity="${3:-}"
    local rule_id="${4:-}"
    local source_name="${5:-}"
    local entity="${6:-}"
    local count="${7:-0}"
    local description="${8:-}"
    local sample="${9:-}"

    if [[ -z "$alerts_file" ]]; then
        log_warn "ALERTS_FILE no definido; se omite escritura en bandeja local."
        return "${E_OK}"
    fi

    local alerts_dir
    alerts_dir="$(dirname "$alerts_file")"
    if [[ ! -d "$alerts_dir" ]]; then
        mkdir -p -- "$alerts_dir" 2>/dev/null || {
            log_warn "No se pudo crear el directorio para alertas: ${alerts_dir}"
            return "${E_IO}"
        }
    fi

    local clean_ts clean_sev clean_rule clean_src clean_ent clean_cnt clean_desc clean_sample
    clean_ts="$(sanitize_field "$timestamp")"
    clean_sev="$(sanitize_field "$severity")"
    clean_rule="$(sanitize_field "$rule_id")"
    clean_src="$(sanitize_field "$source_name")"
    clean_ent="$(sanitize_field "$entity")"
    clean_cnt="$(sanitize_field "$count")"
    clean_desc="$(sanitize_field "$description")"
    clean_sample="$(sanitize_field "$sample")"

    if ! printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
        "$clean_ts" "$clean_sev" "$clean_rule" "$clean_src" \
        "$clean_ent" "$clean_cnt" "$clean_desc" "$clean_sample" >> "$alerts_file"; then
        log_warn "No se pudo escribir la alerta en: ${alerts_file}"
        return "${E_IO}"
    fi

    return "${E_OK}"
}

# Envia una alerta por correo usando mail, mailx o msmtp sin abortar si falta el cliente.
send_email_alert() {
    local recipient="${1:-}"
    local subject="${2:-}"
    local body="${3:-}"

    if [[ "${EMAIL_ENABLED:-false}" != "true" ]]; then
        return "${E_OK}"
    fi

    if [[ -z "$recipient" ]]; then
        log_warn "Destinatario de correo vacio; alerta por correo omitida."
        return "${E_OK}"
    fi

    if command -v mail >/dev/null 2>&1; then
        if ! printf '%s\n' "$body" | mail -s "$subject" "$recipient" 2>/dev/null; then
            log_warn "Fallo el envio de correo con 'mail' hacia ${recipient}."
        fi
    elif command -v mailx >/dev/null 2>&1; then
        if ! printf '%s\n' "$body" | mailx -s "$subject" "$recipient" 2>/dev/null; then
            log_warn "Fallo el envio de correo con 'mailx' hacia ${recipient}."
        fi
    elif command -v msmtp >/dev/null 2>&1; then
        if ! printf 'To: %s\nSubject: %s\n\n%s\n' "$recipient" "$subject" "$body" | msmtp "$recipient" 2>/dev/null; then
            log_warn "Fallo el envio de correo con 'msmtp' hacia ${recipient}."
        fi
    else
        log_warn "No hay cliente de correo disponible (mail, mailx o msmtp); alerta por correo omitida."
    fi

    return "${E_OK}"
}

# Envia un payload JSON mediante HTTP POST a un webhook si curl esta disponible.
send_webhook_alert() {
    local url="${1:-}"
    local payload_json="${2:-}"

    if [[ -z "$url" ]]; then
        return "${E_OK}"
    fi

    if ! command -v curl >/dev/null 2>&1; then
        log_warn "Comando 'curl' no disponible; alerta por webhook omitida."
        return "${E_OK}"
    fi

    if ! curl --max-time 5 --silent --show-error --fail \
        -H "Content-Type: application/json" \
        -X POST -d "$payload_json" "$url" >/dev/null; then
        log_warn "Fallo el envio de alerta al webhook: ${url}"
    fi

    return "${E_OK}"
}

# Coordina filtro de severidad, cooldown, registro local y canales externos de alerta.
dispatch_alert() {
    local state_dir="${1:-}"
    local alerts_file="${2:-}"
    local cooldown_sec="${3:-0}"
    local min_severity="${4:-HIGH}"
    local dry_run="${5:-false}"
    local timestamp="${6:-}"
    local severity="${7:-LOW}"
    local rule_id="${8:-}"
    local source_name="${9:-}"
    local entity="${10:-}"
    local count="${11:-0}"
    local description="${12:-}"
    local sample="${13:-}"

    local sev_num min_sev_num
    sev_num="$(dlm_severity_num "$severity")"
    min_sev_num="$(dlm_severity_num "$min_severity")"

    if (( sev_num < min_sev_num )); then
        log_debug "Alerta ${rule_id} (${severity}) por debajo de severidad minima (${min_severity}); omitida."
        DLM_LAST_ALERT_STATUS="skipped_severity"
        return "${E_OK}"
    fi

    if is_in_cooldown "$state_dir" "$rule_id" "$entity" "$cooldown_sec"; then
        log_debug "Alerta ${rule_id} para '${entity}' en periodo de enfriamiento (${cooldown_sec}s); omitida."
        DLM_LAST_ALERT_STATUS="skipped_cooldown"
        return "${E_OK}"
    fi

    local summary
    summary="[${severity}] ${rule_id} | origen=${source_name} | entidad=${entity} | eventos=${count} | ${description}"

    if [[ "$dry_run" == "true" ]]; then
        log_info "[SIMULACION] ${summary}"
        DLM_LAST_ALERT_STATUS="dry_run"
        return "${E_OK}"
    fi

    if [[ "${severity^^}" == "CRITICAL" ]]; then
        log_critical "$summary"
    else
        log_warn "$summary"
    fi

    append_alert_inbox "$alerts_file" "$timestamp" "$severity" "$rule_id" "$source_name" "$entity" "$count" "$description" "$sample" || true
    send_syslog_alert "$severity" "$summary"

    if [[ "${EMAIL_ENABLED:-false}" == "true" ]]; then
        local subject body
        subject="[debian-log-monitor] [${severity}] ${rule_id} (${entity})"
        body=$(printf 'Fecha: %s\nSeveridad: %s\nRegla: %s\nOrigen: %s\nEntidad: %s\nOcurrencias: %s\nDescripcion: %s\nMuestra: %s\n' \
            "$timestamp" "$severity" "$rule_id" "$source_name" "$entity" "$count" "$description" "$sample")
        send_email_alert "${EMAIL_TO:-root@localhost}" "$subject" "$body"
    fi

    if [[ -n "${WEBHOOK_URL:-}" ]]; then
        local payload
        payload=$(printf '{"timestamp":"%s","severity":"%s","rule_id":"%s","source":"%s","entity":"%s","count":%s,"description":"%s","sample":"%s"}' \
            "$(json_escape "$timestamp")" \
            "$(json_escape "$severity")" \
            "$(json_escape "$rule_id")" \
            "$(json_escape "$source_name")" \
            "$(json_escape "$entity")" \
            "${count:-0}" \
            "$(json_escape "$description")" \
            "$(json_escape "$sample")")
        send_webhook_alert "$WEBHOOK_URL" "$payload"
    fi

    record_cooldown "$state_dir" "$rule_id" "$entity" || true
    # shellcheck disable=SC2034
    DLM_LAST_ALERT_STATUS="dispatched"
    return "${E_OK}"
}
