#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR
# Generador de escenarios realistas de logs Debian para pruebas controladas y demos.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_NAME="$(basename -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source=../lib/common.sh
source "${PROJECT_ROOT}/lib/common.sh"
# shellcheck source=../lib/validators.sh
source "${PROJECT_ROOT}/lib/validators.sh"

OPT_OUTPUT_DIR="./tmp/sim_logs"
OPT_SCENARIO="full"
OPT_APPEND="false"
OPT_VERBOSE="false"
OPT_QUIET="false"

# Muestra la ayuda de uso del comando.
show_help() {
    cat <<EOF
Uso: ${SCRIPT_NAME} [OPCIONES]

Genera archivos de log realistas con formato Debian para probar reglas,
lectura incremental, rotacion de archivos y generacion de reportes.

Opciones:
  -d, --output-dir <dir>       Directorio de salida (por defecto: ./tmp/sim_logs)
  -s, --scenario <nombre>      Escenario a generar (por defecto: full):
                                 full       Combina bruteforce, kernel, web y trafico normal
                                 bruteforce Ataques SSH, acceso root y fallos de sudo
                                 kernel     OOM Killer, error EXT4, disco lleno y fallo systemd
                                 web        Pico de errores HTTP 502/503 en nginx y trafico 200
                                 rotate     Rota auth.log a auth.log.1 y crea un nuevo inodo
                                 clean      Solo eventos informativos normales (0 alertas)
      --append                 Agrega lineas al final sin sobrescribir archivos existentes
  -v, --verbose                Activa mensajes de depuracion (DEBUG)
  -q, --quiet                  Suprime mensajes informativos en consola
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
            -d|--output-dir)
                require_opt_arg "$1" "${2:-}"
                OPT_OUTPUT_DIR="$2"
                shift 2
                ;;
            -s|--scenario)
                require_opt_arg "$1" "${2:-}"
                OPT_SCENARIO="${2,,}"
                shift 2
                ;;
            --append)
                OPT_APPEND="true"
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

# Prepara un archivo de log (trunca si no se paso --append).
prepare_log_file() {
    local path="$1"
    if [[ "$OPT_APPEND" != "true" ]]; then
        : > "$path"
    else
        touch -- "$path"
    fi
}

# Devuelve una marca de tiempo estilo syslog (Mes Dia HH:MM:SS).
syslog_ts() {
    LC_ALL=C date '+%b %e %H:%M:%S'
}

# Devuelve una marca de tiempo estilo nginx (DD/Mon/YYYY:HH:MM:SS +TZ).
nginx_ts() {
    LC_ALL=C date '+%d/%b/%Y:%H:%M:%S %z'
}

# Escribe eventos de autenticacion normales (ruido benigno).
write_auth_noise() {
    local auth_file="$1"
    local ts host
    ts="$(syslog_ts)"
    host="debian-srv01"
    {
        printf '%s %s sshd[21011]: Accepted publickey for deploy from 10.10.0.5 port 50122 ssh2: ED25519 SHA256:deploykey01\n' "$ts" "$host"
        printf '%s %s sshd[21011]: pam_unix(sshd:session): session opened for user deploy(uid=1000) by (uid=0)\n' "$ts" "$host"
        printf '%s %s CRON[21040]: pam_unix(cron:session): session opened for user root(uid=0) by (uid=0)\n' "$ts" "$host"
        printf '%s %s CRON[21040]: pam_unix(cron:session): session closed for user root\n' "$ts" "$host"
    } >> "$auth_file"
}

# Escribe eventos de sistema normales en syslog.log.
write_syslog_noise() {
    local syslog_file="$1"
    local ts host
    ts="$(syslog_ts)"
    host="debian-srv01"
    {
        printf '%s %s systemd[1]: Starting Daily apt download activities...\n' "$ts" "$host"
        printf '%s %s systemd[1]: Finished Daily apt download activities.\n' "$ts" "$host"
        printf '%s %s cron[912]: (root) CMD (cd / && run-parts --report /etc/cron.hourly)\n' "$ts" "$host"
    } >> "$syslog_file"
}

# Escribe trafico web normal (HTTP 200) en nginx_error.log.
write_web_noise() {
    local web_file="$1"
    local ts
    ts="$(nginx_ts)"
    {
        printf '10.20.1.11 - - [%s] "GET /health HTTP/1.1" 200 18 "-" "curl/7.88.1"\n' "$ts"
        printf '10.20.1.12 - - [%s] "GET /index.html HTTP/1.1" 200 4120 "-" "Mozilla/5.0"\n' "$ts"
        printf '10.20.1.13 - - [%s] "POST /api/v1/metrics HTTP/1.1" 200 94 "-" "agent/1.0"\n' "$ts"
    } >> "$web_file"
}

# Escenario bruteforce: fuerza bruta SSH, acceso root y fallos sudo.
write_bruteforce_events() {
    local auth_file="$1"
    local ts host i
    ts="$(syslog_ts)"
    host="debian-srv01"

    {
        for i in 1 2 3 4 5 6 7 8; do
            printf '%s %s sshd[2410%d]: Failed password for invalid user admin from 192.168.50.77 port 5432%d ssh2\n' "$ts" "$host" "$i" "$i"
        done

        for i in 1 2; do
            printf '%s %s sshd[2420%d]: Failed password for devops from 10.0.0.15 port 4120%d ssh2\n' "$ts" "$host" "$i" "$i"
        done

        printf '%s %s sshd[24301]: Accepted publickey for root from 203.0.113.42 port 51922 ssh2: ED25519 SHA256:rootkeydemo\n' "$ts" "$host"

        for i in 1 2 3 4; do
            printf '%s %s sudo: operador : 1 incorrect password attempt ; TTY=pts/1 ; PWD=/home/operador ; USER=root ; COMMAND=/usr/bin/cat /etc/shadow\n' "$ts" "$host"
        done
    } >> "$auth_file"
}

# Escenario kernel: OOM, error EXT4, disco lleno y fallo de unidad systemd.
write_kernel_events() {
    local syslog_file="$1"
    local ts host
    ts="$(syslog_ts)"
    host="debian-srv01"

    {
        printf '%s %s kernel: [148291.402113] Out of memory: Killed process 4812 (java) total-vm:4194304kB, anon-rss:3145728kB, file-rss:0kB\n' "$ts" "$host"
        printf '%s %s kernel: [148295.881002] EXT4-fs error (device sda1): ext4_find_entry:1663: inode #262145: comm cron: reading directory lblock 0\n' "$ts" "$host"
        printf '%s %s rsyslogd: file '\''/var/log/syslog'\'': write error: No space left on device [v8.2302.0]\n' "$ts" "$host"
        printf '%s %s systemd[1]: Failed to start postgresql.service - PostgreSQL Cluster 15-main.\n' "$ts" "$host"
        printf '%s %s systemd[1]: Failed to start postgresql.service - PostgreSQL Cluster 15-main.\n' "$ts" "$host"
    } >> "$syslog_file"
}

# Escenario web: pico de errores 502/503 en nginx mas trafico normal 200.
write_web_events() {
    local web_file="$1"
    local ts i
    ts="$(nginx_ts)"

    {
        for i in 1 2 3 4 5; do
            printf '192.168.10.25 - - [%s] "GET /api/v1/orders?req=%d HTTP/1.1" 502 552 "-" "Mozilla/5.0"\n' "$ts" "$i"
        done
        for i in 1 2; do
            printf '192.168.10.26 - - [%s] "GET /api/v1/payments?req=%d HTTP/1.1" 503 498 "-" "Mozilla/5.0"\n' "$ts" "$i"
        done
    } >> "$web_file"
    write_web_noise "$web_file"
}

# Escenario rotate: mueve auth.log a auth.log.1, crea nuevo inodo y agrega ataque SSH.
run_rotate_scenario() {
    local auth_file="${OPT_OUTPUT_DIR}/auth.log"
    local rotated_file="${OPT_OUTPUT_DIR}/auth.log.1"
    local ts host i
    ts="$(syslog_ts)"
    host="debian-srv01"

    if [[ -f "$auth_file" ]]; then
        mv -f -- "$auth_file" "$rotated_file"
    else
        printf '%s %s sshd[10001]: Server listening on 0.0.0.0 port 22.\n' "$ts" "$host" > "$rotated_file"
    fi

    : > "$auth_file"
    {
        for i in 1 2 3 4 5 6; do
            printf '%s %s sshd[2910%d]: Failed password for invalid user backup from 198.51.100.99 port 6010%d ssh2\n' "$ts" "$host" "$i" "$i"
        done
    } >> "$auth_file"

    log_info "Rotacion simulada: ${auth_file} -> ${rotated_file} (nuevo archivo con 6 intentos SSH desde 198.51.100.99)."
}

main() {
    setup_traps
    parse_args "$@"

    if [[ "$OPT_VERBOSE" == "true" ]]; then
        DLM_LOG_LEVEL="DEBUG"
    fi
    DLM_QUIET="$OPT_QUIET"

    require_commands date mv touch || exit "$?"

    case "$OPT_SCENARIO" in
        full|bruteforce|kernel|web|rotate|clean) ;;
        *)
            die "${E_USAGE}" "Escenario invalido: '${OPT_SCENARIO}'. Valores permitidos: full, bruteforce, kernel, web, rotate, clean."
            ;;
    esac

    validate_dir_writable "$OPT_OUTPUT_DIR" "true" || exit "$?"

    local auth_file="${OPT_OUTPUT_DIR}/auth.log"
    local syslog_file="${OPT_OUTPUT_DIR}/syslog.log"
    local web_file="${OPT_OUTPUT_DIR}/nginx_error.log"

    case "$OPT_SCENARIO" in
        bruteforce)
            prepare_log_file "$auth_file"
            write_bruteforce_events "$auth_file"
            log_info "Escenario 'bruteforce' generado en ${auth_file}."
            ;;
        kernel)
            prepare_log_file "$syslog_file"
            write_kernel_events "$syslog_file"
            log_info "Escenario 'kernel' generado en ${syslog_file}."
            ;;
        web)
            prepare_log_file "$web_file"
            write_web_events "$web_file"
            log_info "Escenario 'web' generado en ${web_file}."
            ;;
        full)
            prepare_log_file "$auth_file"
            prepare_log_file "$syslog_file"
            prepare_log_file "$web_file"
            write_auth_noise "$auth_file"
            write_bruteforce_events "$auth_file"
            write_syslog_noise "$syslog_file"
            write_kernel_events "$syslog_file"
            write_web_events "$web_file"
            log_info "Escenario 'full' generado en ${OPT_OUTPUT_DIR}."
            ;;
        rotate)
            run_rotate_scenario
            ;;
        clean)
            prepare_log_file "$auth_file"
            prepare_log_file "$syslog_file"
            prepare_log_file "$web_file"
            write_auth_noise "$auth_file"
            write_syslog_noise "$syslog_file"
            write_web_noise "$web_file"
            log_info "Escenario 'clean' generado en ${OPT_OUTPUT_DIR} (sin incidentes)."
            ;;
    esac
}

main "$@"
