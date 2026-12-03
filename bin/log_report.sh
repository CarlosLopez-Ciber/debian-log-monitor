#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Generador de informes consolidados a partir de events.tsv en formato TXT, Markdown o HTML.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_NAME="$(basename -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../lib/common.sh
source "${PROJECT_ROOT}/lib/common.sh"
# shellcheck source=../lib/validators.sh
source "${PROJECT_ROOT}/lib/validators.sh"

# Valores por defecto
EVENTS_FILE="/var/lib/debian-log-monitor/events.tsv"
REPORT_DIR="/var/log/debian-log-monitor/reports"
MONITOR_LOG_FILE="/var/log/debian-log-monitor/monitor.log"
LOG_LEVEL="INFO"

# Opciones CLI
OPT_CONFIG=""
OPT_INPUT=""
OPT_OUTPUT=""
OPT_FORMAT="md"
OPT_PERIOD="all"
OPT_TOP="5"
OPT_VERBOSE="false"
OPT_QUIET="false"

# Muestra la ayuda de uso del comando.
show_help() {
    cat <<EOF
Uso: ${SCRIPT_NAME} [OPCIONES]

Procesa el historial de eventos (events.tsv) con awk y sed y genera un
informe consolidado en texto plano, Markdown o HTML5.

Opciones:
  -c, --config <archivo>       Archivo de configuracion (por defecto: config/monitor.conf)
  -i, --input <events.tsv>     Archivo TSV de eventos (sobrescribe EVENTS_FILE)
  -o, --output <archivo>       Ruta del informe de salida
  -F, --format <txt|md|html>   Formato del informe (por defecto: md)
      --period <all|daily|weekly>
                               Periodo de analisis por fecha ISO-8601 (por defecto: all)
      --top <N>                Cantidad de elementos en rankings Top N (por defecto: 5)
  -v, --verbose                Activa mensajes de depuracion (DEBUG)
  -q, --quiet                  Suprime mensajes informativos en stderr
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
            -i|--input)
                require_opt_arg "$1" "${2:-}"
                OPT_INPUT="$2"
                shift 2
                ;;
            -o|--output)
                require_opt_arg "$1" "${2:-}"
                OPT_OUTPUT="$2"
                shift 2
                ;;
            -F|--format)
                require_opt_arg "$1" "${2:-}"
                OPT_FORMAT="${2,,}"
                shift 2
                ;;
            --period)
                require_opt_arg "$1" "${2:-}"
                OPT_PERIOD="${2,,}"
                shift 2
                ;;
            --top)
                require_opt_arg "$1" "${2:-}"
                OPT_TOP="$2"
                shift 2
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

# Carga configuracion y aplica overrides de CLI.
apply_configuration() {
    local default_conf="${PROJECT_ROOT}/config/monitor.conf"
    if [[ -n "$OPT_CONFIG" ]]; then
        load_config_safe "$OPT_CONFIG" || exit "$?"
    elif [[ -r "$default_conf" ]]; then
        load_config_safe "$default_conf" || exit "$?"
    fi

    if [[ -n "$OPT_INPUT" ]]; then
        EVENTS_FILE="$OPT_INPUT"
    fi

    DLM_LOG_LEVEL="$LOG_LEVEL"
    if [[ "$OPT_VERBOSE" == "true" ]]; then
        DLM_LOG_LEVEL="DEBUG"
    fi
    DLM_QUIET="$OPT_QUIET"
    DLM_LOG_FILE="$MONITOR_LOG_FILE"
}

# Valida dependencias, formato, periodo, top y rutas de entrada y salida.
validate_environment() {
    require_commands awk sed date sort head tail mktemp || exit "$?"

    case "$OPT_FORMAT" in
        txt|md|html) ;;
        *)
            die "${E_USAGE}" "Formato invalido: '${OPT_FORMAT}'. Valores permitidos: txt, md, html."
            ;;
    esac

    case "$OPT_PERIOD" in
        all|daily|weekly) ;;
        *)
            die "${E_USAGE}" "Periodo invalido: '${OPT_PERIOD}'. Valores permitidos: all, daily, weekly."
            ;;
    esac

    validate_positive_int "$OPT_TOP" "--top" || exit "$?"

    if [[ -n "$OPT_INPUT" ]]; then
        validate_file_readable "$EVENTS_FILE" "archivo de eventos" || exit "$?"
    elif [[ -e "$EVENTS_FILE" ]]; then
        validate_file_readable "$EVENTS_FILE" "archivo de eventos" || exit "$?"
    else
        log_warn "Archivo de eventos inexistente (${EVENTS_FILE}); se generara un informe vacio."
    fi

    if [[ -z "$OPT_OUTPUT" ]]; then
        local stamp
        stamp="$(date '+%Y%m%d_%H%M%S')"
        OPT_OUTPUT="${REPORT_DIR}/reporte_${stamp}.${OPT_FORMAT}"
    fi

    validate_dir_writable "$(dirname -- "$OPT_OUTPUT")" "true" || exit "$?"
}

# Escapa caracteres HTML especiales usando sed para evitar inyeccion de marcado.
escape_html() {
    printf '%s' "${1:-}" | sed \
        -e 's/&/\&amp;/g' \
        -e 's/</\&lt;/g' \
        -e 's/>/\&gt;/g' \
        -e 's/"/\&quot;/g' \
        -e "s/'/\&#39;/g"
}

# Escapa barras verticales y acentos graves para celdas de tablas Markdown.
escape_md() {
    local text="${1:-}"
    local bt=$'\x60'
    text="${text//|/\\|}"
    text="${text//${bt}/\\${bt}}"
    printf '%s' "$text"
}

# Calcula la fecha limite ISO-8601 (YYYY-MM-DDTHH:MM:SS) segun el periodo seleccionado.
compute_cutoff_date() {
    case "$OPT_PERIOD" in
        daily)
            date -d '24 hours ago' '+%Y-%m-%dT%H:%M:%S'
            ;;
        weekly)
            date -d '7 days ago' '+%Y-%m-%dT%H:%M:%S'
            ;;
        all)
            printf ''
            ;;
    esac
}

# Filtra events.tsv limpiando retornos CR, saltando cabecera y aplicando ventana de fecha.
filter_events_by_period() {
    local input_file="$1"
    local cutoff="$2"
    local out_file="$3"

    : > "$out_file"
    if [[ ! -s "$input_file" ]]; then
        return "${E_OK}"
    fi

    local cr=$'\r'
    sed "s/${cr}//g" -- "$input_file" | awk -F'\t' -v cutoff="$cutoff" '
        NR == 1 && $1 == "timestamp" { next }
        NF < 7 { next }
        {
            ts_cmp = substr($1, 1, 19)
            if (cutoff != "" && ts_cmp < cutoff) {
                next
            }
            print $0
        }
    ' > "$out_file"
}

# Agrega ranking Top N por columna (entity=5, rule_id=3, source=4).
build_top_ranking() {
    local filtered_file="$1"
    local col_idx="$2"
    local top_n="$3"
    local out_file="$4"

    : > "$out_file"
    if [[ ! -s "$filtered_file" ]]; then
        return "${E_OK}"
    fi

    local tmp_sorted=""
    make_temp_file "dlm_rank" tmp_sorted || exit "${E_IO}"

    awk -F'\t' -v col="$col_idx" '
        {
            key = $col
            if (key == "") {
                key = "(sin_dato)"
            }
            inc[key]++
            occ[key] += ($6 + 0)
        }
        END {
            for (k in inc) {
                printf "%s\t%d\t%d\n", k, inc[k], occ[k]
            }
        }
    ' "$filtered_file" | sort -t $'\t' -k2,2nr -k3,3nr -k1,1 > "$tmp_sorted"

    head -n "$top_n" "$tmp_sorted" > "$out_file"
}

# Extrae los ultimos 15 eventos CRITICAL o HIGH.
extract_recent_high_critical() {
    local filtered_file="$1"
    local out_file="$2"

    : > "$out_file"
    if [[ ! -s "$filtered_file" ]]; then
        return "${E_OK}"
    fi

    local tmp_hc=""
    make_temp_file "dlm_hc" tmp_hc || exit "${E_IO}"

    awk -F'\t' '$2 == "CRITICAL" || $2 == "HIGH" { print $0 }' "$filtered_file" > "$tmp_hc"
    tail -n 15 "$tmp_hc" > "$out_file"
}

# Genera el reporte en formato texto plano (.txt).
render_txt_report() {
    local out_file="$1"
    local generated_at="$2"
    local host_name="$3"
    local total_inc="$4"
    local total_occ="$5"
    local c_crit="$6"
    local p_crit="$7"
    local c_high="$8"
    local p_high="$9"
    local c_med="${10}"
    local p_med="${11}"
    local c_low="${12}"
    local p_low="${13}"
    local top_entities_file="${14}"
    local top_rules_file="${15}"
    local top_sources_file="${16}"
    local recent_hc_file="${17}"

    local key inc occ ts sev rule src ent cnt desc sample

    {
        printf '========================================================================\n'
        printf 'INFORME DE MONITOREO DE LOGS (debian-log-monitor v%s)\n' "$DLM_VERSION"
        printf '========================================================================\n'
        printf 'Fecha de generacion : %s\n' "$generated_at"
        printf 'Servidor            : %s\n' "$host_name"
        printf 'Periodo analizado   : %s\n' "$OPT_PERIOD"
        printf 'Archivo de eventos  : %s\n\n' "$EVENTS_FILE"

        if (( total_inc == 0 )); then
            printf 'ESTADO: Sin eventos criticos en el periodo analizado.\n'
            printf 'Total de incidentes : 0\n'
            printf 'Total de eventos    : 0\n'
            return "${E_OK}"
        fi

        printf '1. RESUMEN GENERAL\n'
        printf -- '------------------------------------------------------------------------\n'
        printf 'Total de incidentes registrados : %s\n' "$total_inc"
        printf 'Total de ocurrencias acumuladas : %s\n\n' "$total_occ"

        printf '2. DISTRIBUCION POR SEVERIDAD\n'
        printf -- '------------------------------------------------------------------------\n'
        printf '%-12s %12s %12s\n' 'SEVERIDAD' 'INCIDENTES' 'PORCENTAJE'
        printf '%-12s %12s %11s%%\n' 'CRITICAL' "$c_crit" "$p_crit"
        printf '%-12s %12s %11s%%\n' 'HIGH' "$c_high" "$p_high"
        printf '%-12s %12s %11s%%\n' 'MEDIUM' "$c_med" "$p_med"
        printf '%-12s %12s %11s%%\n\n' 'LOW' "$c_low" "$p_low"

        printf '3. TOP %s ENTIDADES CON MAS INCIDENTES\n' "$OPT_TOP"
        printf -- '------------------------------------------------------------------------\n'
        printf '%-30s %12s %14s\n' 'ENTIDAD' 'INCIDENTES' 'OCURRENCIAS'
        while IFS=$'\t' read -r key inc occ; do
            printf '%-30s %12s %14s\n' "$key" "$inc" "$occ"
        done < "$top_entities_file"
        printf '\n'

        printf '4. TOP %s REGLAS DISPARADAS\n' "$OPT_TOP"
        printf -- '------------------------------------------------------------------------\n'
        printf '%-30s %12s %14s\n' 'REGLA' 'INCIDENTES' 'OCURRENCIAS'
        while IFS=$'\t' read -r key inc occ; do
            printf '%-30s %12s %14s\n' "$key" "$inc" "$occ"
        done < "$top_rules_file"
        printf '\n'

        printf '5. TOP %s FUENTES DE LOG AFECTADAS\n' "$OPT_TOP"
        printf -- '------------------------------------------------------------------------\n'
        printf '%-30s %12s %14s\n' 'FUENTE' 'INCIDENTES' 'OCURRENCIAS'
        while IFS=$'\t' read -r key inc occ; do
            printf '%-30s %12s %14s\n' "$key" "$inc" "$occ"
        done < "$top_sources_file"
        printf '\n'

        printf '6. ULTIMOS 15 EVENTOS CRITICAL O HIGH\n'
        printf -- '------------------------------------------------------------------------\n'
        if [[ ! -s "$recent_hc_file" ]]; then
            printf 'Sin eventos criticos en el periodo analizado.\n'
        else
            while IFS=$'\t' read -r ts sev rule src ent cnt desc sample; do
                printf '[%s] [%s] %s | fuente=%s | entidad=%s | eventos=%s\n' \
                    "$ts" "$sev" "$rule" "$src" "$ent" "$cnt"
                printf '  Descripcion: %s\n' "$desc"
                if [[ -n "${sample:-}" ]]; then
                    printf '  Muestra    : %s\n' "$sample"
                fi
            done < "$recent_hc_file"
        fi
    } > "$out_file"
}

# Genera el reporte en formato Markdown (.md).
render_md_report() {
    local out_file="$1"
    local generated_at="$2"
    local host_name="$3"
    local total_inc="$4"
    local total_occ="$5"
    local c_crit="$6"
    local p_crit="$7"
    local c_high="$8"
    local p_high="$9"
    local c_med="${10}"
    local p_med="${11}"
    local c_low="${12}"
    local p_low="${13}"
    local top_entities_file="${14}"
    local top_rules_file="${15}"
    local top_sources_file="${16}"
    local recent_hc_file="${17}"

    local key inc occ ts sev rule src ent cnt desc sample
    local bt=$'\x60'

    {
        printf '# Informe de monitoreo de logs\n\n'
        printf -- '- **Version del monitor:** %s%s%s\n' "$bt" "$DLM_VERSION" "$bt"
        printf -- '- **Fecha de generacion:** %s%s%s\n' "$bt" "$generated_at" "$bt"
        printf -- '- **Servidor:** %s%s%s\n' "$bt" "$host_name" "$bt"
        printf -- '- **Periodo analizado:** %s%s%s\n' "$bt" "$OPT_PERIOD" "$bt"
        printf -- '- **Archivo fuente:** %s%s%s\n\n' "$bt" "$EVENTS_FILE" "$bt"

        if (( total_inc == 0 )); then
            printf '> Sin eventos criticos en el periodo analizado.\n\n'
            printf '| Metrica | Valor |\n'
            printf '| --- | ---: |\n'
            printf '| Incidentes registrados | 0 |\n'
            printf '| Ocurrencias acumuladas | 0 |\n'
            return "${E_OK}"
        fi

        printf '## Resumen general\n\n'
        printf '| Metrica | Valor |\n'
        printf '| --- | ---: |\n'
        printf '| Incidentes registrados | %s |\n' "$total_inc"
        printf '| Ocurrencias acumuladas | %s |\n\n' "$total_occ"

        printf '## Distribucion por severidad\n\n'
        printf '| Severidad | Incidentes | Porcentaje |\n'
        printf '| --- | ---: | ---: |\n'
        printf '| CRITICAL | %s | %s%% |\n' "$c_crit" "$p_crit"
        printf '| HIGH | %s | %s%% |\n' "$c_high" "$p_high"
        printf '| MEDIUM | %s | %s%% |\n' "$c_med" "$p_med"
        printf '| LOW | %s | %s%% |\n\n' "$c_low" "$p_low"

        printf '## Top %s entidades afectadas\n\n' "$OPT_TOP"
        printf '| Entidad | Incidentes | Ocurrencias |\n'
        printf '| --- | ---: | ---: |\n'
        while IFS=$'\t' read -r key inc occ; do
            printf '| %s | %s | %s |\n' "$(escape_md "$key")" "$inc" "$occ"
        done < "$top_entities_file"
        printf '\n'

        printf '## Top %s reglas disparadas\n\n' "$OPT_TOP"
        printf '| Regla | Incidentes | Ocurrencias |\n'
        printf '| --- | ---: | ---: |\n'
        while IFS=$'\t' read -r key inc occ; do
            printf '| %s | %s | %s |\n' "$(escape_md "$key")" "$inc" "$occ"
        done < "$top_rules_file"
        printf '\n'

        printf '## Top %s fuentes de log afectadas\n\n' "$OPT_TOP"
        printf '| Fuente | Incidentes | Ocurrencias |\n'
        printf '| --- | ---: | ---: |\n'
        while IFS=$'\t' read -r key inc occ; do
            printf '| %s | %s | %s |\n' "$(escape_md "$key")" "$inc" "$occ"
        done < "$top_sources_file"
        printf '\n'

        printf '## Ultimos 15 eventos CRITICAL o HIGH\n\n'
        if [[ ! -s "$recent_hc_file" ]]; then
            printf 'Sin eventos criticos en el periodo analizado.\n'
        else
            printf '| Fecha | Severidad | Regla | Fuente | Entidad | Ocurrencias | Descripcion |\n'
            printf '| --- | --- | --- | --- | --- | ---: | --- |\n'
            while IFS=$'\t' read -r ts sev rule src ent cnt desc sample; do
                printf '| %s | %s | %s | %s | %s | %s | %s |\n' \
                    "$(escape_md "$ts")" \
                    "$(escape_md "$sev")" \
                    "$(escape_md "$rule")" \
                    "$(escape_md "$src")" \
                    "$(escape_md "$ent")" \
                    "$cnt" \
                    "$(escape_md "$desc")"
            done < "$recent_hc_file"
        fi
    } > "$out_file"
}

# Genera el reporte en formato HTML5 con estilos embebidos y escapado seguro.
render_html_report() {
    local out_file="$1"
    local generated_at="$2"
    local host_name="$3"
    local total_inc="$4"
    local total_occ="$5"
    local c_crit="$6"
    local p_crit="$7"
    local c_high="$8"
    local p_high="$9"
    local c_med="${10}"
    local p_med="${11}"
    local c_low="${12}"
    local p_low="${13}"
    local top_entities_file="${14}"
    local top_rules_file="${15}"
    local top_sources_file="${16}"
    local recent_hc_file="${17}"

    local esc_host esc_events esc_gen esc_period
    esc_host="$(escape_html "$host_name")"
    esc_events="$(escape_html "$EVENTS_FILE")"
    esc_gen="$(escape_html "$generated_at")"
    esc_period="$(escape_html "$OPT_PERIOD")"

    local key inc occ ts sev rule src ent cnt desc sample

    {
        cat <<EOF
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Informe de monitoreo de logs - ${esc_host}</title>
<style>
  body { font-family: system-ui, -apple-system, Segoe UI, Roboto, sans-serif; background: #f5f7fa; color: #1f2937; margin: 0; padding: 24px; }
  .container { max-width: 1080px; margin: 0 auto; background: #ffffff; border: 1px solid #e5e7eb; border-radius: 8px; padding: 24px; }
  h1 { margin-top: 0; font-size: 1.6rem; color: #111827; }
  h2 { margin-top: 28px; font-size: 1.15rem; border-bottom: 1px solid #e5e7eb; padding-bottom: 6px; }
  .meta { display: grid; grid-template-columns: repeat(auto-fit, minmax(220px, 1fr)); gap: 12px; background: #f9fafb; padding: 12px; border-radius: 6px; font-size: 0.9rem; }
  .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 12px; margin-top: 16px; }
  .card { background: #f9fafb; border: 1px solid #e5e7eb; border-radius: 6px; padding: 12px; text-align: center; }
  .card .num { font-size: 1.5rem; font-weight: 700; }
  table { width: 100%; border-collapse: collapse; margin-top: 10px; font-size: 0.9rem; }
  th, td { border: 1px solid #e5e7eb; padding: 8px 10px; text-align: left; vertical-align: top; }
  th { background: #f3f4f6; font-weight: 600; }
  td.num, th.num { text-align: right; }
  .badge { display: inline-block; padding: 2px 8px; border-radius: 4px; font-weight: 600; font-size: 0.8rem; color: #ffffff; }
  .sev-CRITICAL { background: #b91c1c; }
  .sev-HIGH { background: #d97706; }
  .sev-MEDIUM { background: #2563eb; }
  .sev-LOW { background: #059669; }
  .empty { padding: 14px; background: #ecfdf5; border: 1px solid #a7f3d0; color: #065f46; border-radius: 6px; margin-top: 16px; }
  code { background: #f3f4f6; padding: 2px 4px; border-radius: 3px; font-size: 0.85em; word-break: break-all; }
</style>
</head>
<body>
<div class="container">
  <h1>Informe de monitoreo de logs (debian-log-monitor v${DLM_VERSION})</h1>
  <div class="meta">
    <div><strong>Servidor:</strong> ${esc_host}</div>
    <div><strong>Generado:</strong> ${esc_gen}</div>
    <div><strong>Periodo:</strong> ${esc_period}</div>
    <div><strong>Fuente:</strong> <code>${esc_events}</code></div>
  </div>
EOF

        if (( total_inc == 0 )); then
            cat <<EOF
  <div class="empty">Sin eventos criticos en el periodo analizado.</div>
</div>
</body>
</html>
EOF
            return "${E_OK}"
        fi

        cat <<EOF
  <div class="cards">
    <div class="card"><div>Incidentes</div><div class="num">${total_inc}</div></div>
    <div class="card"><div>Ocurrencias</div><div class="num">${total_occ}</div></div>
    <div class="card"><div>CRITICAL</div><div class="num" style="color:#b91c1c;">${c_crit}</div></div>
    <div class="card"><div>HIGH</div><div class="num" style="color:#d97706;">${c_high}</div></div>
    <div class="card"><div>MEDIUM</div><div class="num" style="color:#2563eb;">${c_med}</div></div>
    <div class="card"><div>LOW</div><div class="num" style="color:#059669;">${c_low}</div></div>
  </div>

  <h2>Distribucion por severidad</h2>
  <table>
    <thead><tr><th>Severidad</th><th class="num">Incidentes</th><th class="num">Porcentaje</th></tr></thead>
    <tbody>
      <tr><td><span class="badge sev-CRITICAL">CRITICAL</span></td><td class="num">${c_crit}</td><td class="num">${p_crit}%</td></tr>
      <tr><td><span class="badge sev-HIGH">HIGH</span></td><td class="num">${c_high}</td><td class="num">${p_high}%</td></tr>
      <tr><td><span class="badge sev-MEDIUM">MEDIUM</span></td><td class="num">${c_med}</td><td class="num">${p_med}%</td></tr>
      <tr><td><span class="badge sev-LOW">LOW</span></td><td class="num">${c_low}</td><td class="num">${p_low}%</td></tr>
    </tbody>
  </table>

  <h2>Top ${OPT_TOP} entidades afectadas</h2>
  <table>
    <thead><tr><th>Entidad</th><th class="num">Incidentes</th><th class="num">Ocurrencias</th></tr></thead>
    <tbody>
EOF
        while IFS=$'\t' read -r key inc occ; do
            printf '      <tr><td>%s</td><td class="num">%s</td><td class="num">%s</td></tr>\n' \
                "$(escape_html "$key")" "$inc" "$occ"
        done < "$top_entities_file"

        cat <<EOF
    </tbody>
  </table>

  <h2>Top ${OPT_TOP} reglas disparadas</h2>
  <table>
    <thead><tr><th>Regla</th><th class="num">Incidentes</th><th class="num">Ocurrencias</th></tr></thead>
    <tbody>
EOF
        while IFS=$'\t' read -r key inc occ; do
            printf '      <tr><td><code>%s</code></td><td class="num">%s</td><td class="num">%s</td></tr>\n' \
                "$(escape_html "$key")" "$inc" "$occ"
        done < "$top_rules_file"

        cat <<EOF
    </tbody>
  </table>

  <h2>Top ${OPT_TOP} fuentes de log afectadas</h2>
  <table>
    <thead><tr><th>Fuente</th><th class="num">Incidentes</th><th class="num">Ocurrencias</th></tr></thead>
    <tbody>
EOF
        while IFS=$'\t' read -r key inc occ; do
            printf '      <tr><td><code>%s</code></td><td class="num">%s</td><td class="num">%s</td></tr>\n' \
                "$(escape_html "$key")" "$inc" "$occ"
        done < "$top_sources_file"

        printf '    </tbody>\n  </table>\n\n  <h2>Ultimos 15 eventos CRITICAL o HIGH</h2>\n'
        if [[ ! -s "$recent_hc_file" ]]; then
            printf '  <div class="empty">Sin eventos criticos en el periodo analizado.</div>\n'
        else
            cat <<EOF
  <table>
    <thead>
      <tr>
        <th>Fecha</th>
        <th>Severidad</th>
        <th>Regla</th>
        <th>Fuente</th>
        <th>Entidad</th>
        <th class="num">Eventos</th>
        <th>Descripcion</th>
        <th>Muestra</th>
      </tr>
    </thead>
    <tbody>
EOF
            while IFS=$'\t' read -r ts sev rule src ent cnt desc sample; do
                printf '      <tr><td>%s</td><td><span class="badge sev-%s">%s</span></td><td><code>%s</code></td><td>%s</td><td>%s</td><td class="num">%s</td><td>%s</td><td><code>%s</code></td></tr>\n' \
                    "$(escape_html "$ts")" \
                    "$(escape_html "$sev")" \
                    "$(escape_html "$sev")" \
                    "$(escape_html "$rule")" \
                    "$(escape_html "$src")" \
                    "$(escape_html "$ent")" \
                    "$cnt" \
                    "$(escape_html "$desc")" \
                    "$(escape_html "${sample:-}")"
            done < "$recent_hc_file"
            printf '    </tbody>\n  </table>\n'
        fi

        cat <<EOF
</div>
</body>
</html>
EOF
    } > "$out_file"
}

main() {
    setup_traps
    parse_args "$@"
    apply_configuration
    validate_environment

    local cutoff generated_at host_name
    cutoff="$(compute_cutoff_date)"
    generated_at="$(dlm_timestamp)"
    host_name="$(hostname 2>/dev/null || printf 'debian')"

    local filtered_file="" top_entities_file="" top_rules_file="" top_sources_file="" recent_hc_file="" tmp_out=""
    make_temp_file "dlm_rep_filtered" filtered_file || exit "${E_IO}"
    make_temp_file "dlm_rep_entities" top_entities_file || exit "${E_IO}"
    make_temp_file "dlm_rep_rules" top_rules_file || exit "${E_IO}"
    make_temp_file "dlm_rep_sources" top_sources_file || exit "${E_IO}"
    make_temp_file "dlm_rep_recent" recent_hc_file || exit "${E_IO}"
    make_temp_file "dlm_rep_out" tmp_out || exit "${E_IO}"

    if [[ -r "$EVENTS_FILE" ]]; then
        filter_events_by_period "$EVENTS_FILE" "$cutoff" "$filtered_file"
    fi

    local stats_line
    stats_line="$(awk -F'\t' '
        {
            total++
            occ += ($6 + 0)
            sev[$2]++
        }
        END {
            c = sev["CRITICAL"] + 0
            h = sev["HIGH"] + 0
            m = sev["MEDIUM"] + 0
            l = sev["LOW"] + 0
            if (total > 0) {
                pc = sprintf("%.1f", (c * 100.0) / total)
                ph = sprintf("%.1f", (h * 100.0) / total)
                pm = sprintf("%.1f", (m * 100.0) / total)
                pl = sprintf("%.1f", (l * 100.0) / total)
            } else {
                pc = "0.0"; ph = "0.0"; pm = "0.0"; pl = "0.0"
            }
            printf "%d\t%d\t%d\t%s\t%d\t%s\t%d\t%s\t%d\t%s\n", total+0, occ+0, c, pc, h, ph, m, pm, l, pl
        }
    ' "$filtered_file")"

    local total_inc total_occ c_crit p_crit c_high p_high c_med p_med c_low p_low
    IFS=$'\t' read -r total_inc total_occ c_crit p_crit c_high p_high c_med p_med c_low p_low <<< "$stats_line"

    build_top_ranking "$filtered_file" 5 "$OPT_TOP" "$top_entities_file"
    build_top_ranking "$filtered_file" 3 "$OPT_TOP" "$top_rules_file"
    build_top_ranking "$filtered_file" 4 "$OPT_TOP" "$top_sources_file"
    extract_recent_high_critical "$filtered_file" "$recent_hc_file"

    case "$OPT_FORMAT" in
        txt)
            render_txt_report "$tmp_out" "$generated_at" "$host_name" \
                "$total_inc" "$total_occ" \
                "$c_crit" "$p_crit" "$c_high" "$p_high" "$c_med" "$p_med" "$c_low" "$p_low" \
                "$top_entities_file" "$top_rules_file" "$top_sources_file" "$recent_hc_file"
            ;;
        md)
            render_md_report "$tmp_out" "$generated_at" "$host_name" \
                "$total_inc" "$total_occ" \
                "$c_crit" "$p_crit" "$c_high" "$p_high" "$c_med" "$p_med" "$c_low" "$p_low" \
                "$top_entities_file" "$top_rules_file" "$top_sources_file" "$recent_hc_file"
            ;;
        html)
            render_html_report "$tmp_out" "$generated_at" "$host_name" \
                "$total_inc" "$total_occ" \
                "$c_crit" "$p_crit" "$c_high" "$p_high" "$c_med" "$p_med" "$c_low" "$p_low" \
                "$top_entities_file" "$top_rules_file" "$top_sources_file" "$recent_hc_file"
            ;;
    esac

    cp -- "$tmp_out" "$OPT_OUTPUT" || die "${E_IO}" "No se pudo guardar el informe en: ${OPT_OUTPUT}"
    log_info "Informe generado correctamente (${OPT_FORMAT}): ${OPT_OUTPUT}"
    printf '%s\n' "$OPT_OUTPUT"
}

main "$@"
