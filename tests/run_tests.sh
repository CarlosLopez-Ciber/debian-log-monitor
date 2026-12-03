#!/usr/bin/env bash
# Suite de pruebas automatizadas para debian-log-monitor en Debian Linux.

set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Contadores globales de resultados
TESTS_TOTAL=0
TESTS_PASSED=0
TESTS_FAILED=0
START_TIME="$(date '+%s')"

# Directorio temporal autocontenido y PID auxiliar de bloqueo
TEST_TMPDIR=""
LOCK_HOLDER_PID=""

# shellcheck disable=SC2317
cleanup() {
    if [[ -n "$LOCK_HOLDER_PID" ]]; then
        kill "$LOCK_HOLDER_PID" 2>/dev/null || true
        wait "$LOCK_HOLDER_PID" 2>/dev/null || true
        LOCK_HOLDER_PID=""
    fi
    if [[ -n "$TEST_TMPDIR" && -d "$TEST_TMPDIR" ]]; then
        rm -rf -- "$TEST_TMPDIR" 2>/dev/null || true
    fi
}

trap cleanup EXIT INT TERM

# Inicializa el entorno temporal aislado en /tmp.
init_test_env() {
    TEST_TMPDIR="$(mktemp -d /tmp/dlm_tests.XXXXXX)"
}

# Despacha cada caso de prueba por identificador de forma directa.
dispatch_test() {
    case "$1" in
        test_01_bash_syntax) test_01_bash_syntax ;;
        test_02_lf_line_endings) test_02_lf_line_endings ;;
        test_03_invalid_flags) test_03_invalid_flags ;;
        test_04_invalid_config) test_04_invalid_config ;;
        test_05_invalid_rules_regex) test_05_invalid_rules_regex ;;
        test_06_empty_log_dir) test_06_empty_log_dir ;;
        test_07_clean_scenario) test_07_clean_scenario ;;
        test_08_full_dry_run) test_08_full_dry_run ;;
        test_09_full_real_run) test_09_full_real_run ;;
        test_10_incremental_read) test_10_incremental_read ;;
        test_11_cooldown_suppression) test_11_cooldown_suppression ;;
        test_12_log_rotation) test_12_log_rotation ;;
        test_13_concurrency_lock) test_13_concurrency_lock ;;
        test_14_log_alert_pipe) test_14_log_alert_pipe ;;
        test_15_log_report_formats) test_15_log_report_formats ;;
        test_16_log_setup_check_and_dry_run) test_16_log_setup_check_and_dry_run ;;
        *)
            printf 'Caso de prueba desconocido: %s\n' "$1" >&2
            return 1
            ;;
    esac
}

# Registra el resultado de una prueba y actualiza los contadores.
run_test() {
    local test_name="$1"
    local test_func="$2"
    local err_file="${TEST_TMPDIR}/last_error.log"

    TESTS_TOTAL=$(( TESTS_TOTAL + 1 ))
    : > "$err_file"

    if dispatch_test "$test_func" 2>"$err_file"; then
        TESTS_PASSED=$(( TESTS_PASSED + 1 ))
        printf '[PASS] %02d. %s\n' "$TESTS_TOTAL" "$test_name"
    else
        TESTS_FAILED=$(( TESTS_FAILED + 1 ))
        printf '[FAIL] %02d. %s\n' "$TESTS_TOTAL" "$test_name"
        if [[ -s "$err_file" ]]; then
            sed 's/^/       /' "$err_file"
        fi
    fi
}

# Extrae un entero asociado a una clave de un objeto JSON simple.
json_int() {
    local json_text="$1"
    local key="$2"
    local val
    val="$(printf '%s' "$json_text" | sed -n "s/.*\"${key}\":[[:space:]]*\([0-9][0-9]*\).*/\1/p")"
    printf '%s\n' "${val:-}"
}

# Cuenta lineas de un archivo regular.
count_lines() {
    local path="$1"
    if [[ ! -f "$path" ]]; then
        printf '0\n'
        return 0
    fi
    wc -l < "$path" | awk '{print $1}'
}

# Compara igualdad exacta y escribe detalle en stderr si falla.
assert_eq() {
    local expected="$1"
    local actual="$2"
    local label="$3"
    if [[ "$expected" != "$actual" ]]; then
        printf 'Error en %s: se esperaba [%s], se obtuvo [%s].\n' "$label" "$expected" "$actual" >&2
        return 1
    fi
}

# 01. Verificacion de sintaxis Bash en lib/*.sh, bin/*.sh y tests/run_tests.sh.
test_01_bash_syntax() {
    local -a files=(
        "${PROJECT_ROOT}"/lib/*.sh
        "${PROJECT_ROOT}"/bin/*.sh
        "${PROJECT_ROOT}/tests/run_tests.sh"
    )
    local f
    for f in "${files[@]}"; do
        if ! bash -n "$f"; then
            printf 'Fallo de sintaxis Bash en: %s\n' "$f" >&2
            return 1
        fi
    done
}

# 02. Verificacion de finales de linea LF (sin retorno CR) en codigo, config y deploy.
test_02_lf_line_endings() {
    local -a files=(
        "${PROJECT_ROOT}"/lib/*.sh
        "${PROJECT_ROOT}"/bin/*.sh
        "${PROJECT_ROOT}"/config/*.conf
        "${PROJECT_ROOT}/tests/run_tests.sh"
    )
    local f
    while IFS= read -r f; do
        files+=("$f")
    done < <(find "${PROJECT_ROOT}/deploy" -type f | sort)

    for f in "${files[@]}"; do
        if grep -q $'\r' "$f"; then
            printf 'Se detecto fin de linea CRLF (\\r) en: %s\n' "$f" >&2
            return 1
        fi
    done
}

# 03. Validacion negativa: flags invalidas devuelven E_USAGE (2).
test_03_invalid_flags() {
    local rc=0
    bash "${PROJECT_ROOT}/bin/log_monitor.sh" --flag-invalida >/dev/null 2>&1 || rc=$?
    assert_eq "2" "$rc" "log_monitor.sh flag invalida" || return 1

    rc=0
    bash "${PROJECT_ROOT}/bin/log_report.sh" --formato-invalido >/dev/null 2>&1 || rc=$?
    assert_eq "2" "$rc" "log_report.sh flag invalida" || return 1

    rc=0
    bash "${PROJECT_ROOT}/bin/log_alert.sh" --opcion-desconocida >/dev/null 2>&1 || rc=$?
    assert_eq "2" "$rc" "log_alert.sh flag invalida" || return 1

    rc=0
    bash "${PROJECT_ROOT}/bin/log_setup.sh" --accion-invalida >/dev/null 2>&1 || rc=$?
    assert_eq "2" "$rc" "log_setup.sh flag invalida" || return 1
}

# 04. Validacion negativa: configuracion faltante (E_IO=7) o con inyeccion $(...) (E_CONFIG=4).
test_04_invalid_config() {
    local rc=0
    bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --config "${TEST_TMPDIR}/no_existe.conf" \
        --no-syslog --quiet >/dev/null 2>&1 || rc=$?
    assert_eq "7" "$rc" "configuracion faltante" || return 1

    local bad_conf="${TEST_TMPDIR}/injected.conf"
    cat > "$bad_conf" <<'EOF'
LOG_DIR="$(whoami)"
ALERT_MIN_SEVERITY="HIGH"
EOF

    rc=0
    bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --config "$bad_conf" \
        --no-syslog --quiet >/dev/null 2>&1 || rc=$?
    assert_eq "4" "$rc" "configuracion con inyeccion de comando" || return 1
}

# 05. Validacion negativa: archivo de reglas con regex invalida devuelve E_CONFIG (4).
test_05_invalid_rules_regex() {
    local bad_rules="${TEST_TMPDIR}/bad_rules.conf"
    local dummy_logs="${TEST_TMPDIR}/dummy_logs_rules"
    mkdir -p "$dummy_logs"
    printf 'May 10 10:00:00 host sshd[1]: linea de prueba\n' > "${dummy_logs}/auth.log"

    cat > "$bad_rules" <<'EOF'
BROKEN_REGEX|HIGH|1|auth.log*|none|[unclosed|Regla con expresion regular invalida
EOF

    local rc=0
    bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --rules "$bad_rules" \
        --log-dir "$dummy_logs" \
        --var-dir "${TEST_TMPDIR}/var_bad_rules" \
        --lock-file "${TEST_TMPDIR}/bad_rules.lock" \
        --no-syslog --quiet >/dev/null 2>&1 || rc=$?
    assert_eq "4" "$rc" "reglas con regex invalida" || return 1
}

# 06. Validacion negativa: directorio de logs sin archivos legibles devuelve E_IO (7).
test_06_empty_log_dir() {
    local empty_dir="${TEST_TMPDIR}/empty_logs"
    mkdir -p "$empty_dir"

    local rc=0
    bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$empty_dir" \
        --var-dir "${TEST_TMPDIR}/var_empty_dir" \
        --lock-file "${TEST_TMPDIR}/empty_dir.lock" \
        --no-syslog --quiet >/dev/null 2>&1 || rc=$?
    assert_eq "7" "$rc" "directorio de logs vacio" || return 1
}

# 07. Escenario clean: 0 eventos, 0 alertas y codigo de salida 0.
test_07_clean_scenario() {
    local clean_logs="${TEST_TMPDIR}/logs_clean"
    local clean_var="${TEST_TMPDIR}/var_clean"
    local json_out

    bash "${PROJECT_ROOT}/bin/log_simulator.sh" -d "$clean_logs" -s clean --quiet
    json_out="$(bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$clean_logs" \
        --var-dir "$clean_var" \
        --lock-file "${TEST_TMPDIR}/clean.lock" \
        --no-syslog --json --quiet)"

    assert_eq "3" "$(json_int "$json_out" "files_scanned")" "files_scanned clean" || return 1
    assert_eq "0" "$(json_int "$json_out" "events_total")" "events_total clean" || return 1
    assert_eq "0" "$(json_int "$json_out" "alerts_dispatched")" "alerts_dispatched clean" || return 1
}

# 08. Escenario full en modo --dry-run --json: 8 eventos, 0 alertas, sin escribir estado ni TSV.
test_08_full_dry_run() {
    local full_logs="${TEST_TMPDIR}/logs_full"
    local dry_var="${TEST_TMPDIR}/var_dry"
    local json_out

    bash "${PROJECT_ROOT}/bin/log_simulator.sh" -d "$full_logs" -s full --quiet
    json_out="$(bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$full_logs" \
        --var-dir "$dry_var" \
        --lock-file "${TEST_TMPDIR}/dry.lock" \
        --no-syslog --dry-run --json --quiet)"

    assert_eq "8" "$(json_int "$json_out" "events_total")" "events_total dry-run" || return 1
    assert_eq "4" "$(json_int "$json_out" "CRITICAL")" "CRITICAL dry-run" || return 1
    assert_eq "3" "$(json_int "$json_out" "HIGH")" "HIGH dry-run" || return 1
    assert_eq "1" "$(json_int "$json_out" "MEDIUM")" "MEDIUM dry-run" || return 1
    assert_eq "0" "$(json_int "$json_out" "LOW")" "LOW dry-run" || return 1
    assert_eq "0" "$(json_int "$json_out" "alerts_dispatched")" "alerts_dispatched dry-run" || return 1

    if ! grep -q '"dry_run":true' <<< "$json_out"; then
        printf 'El JSON no reporto dry_run=true: %s\n' "$json_out" >&2
        return 1
    fi
    if [[ -e "${dry_var}/events.tsv" ]]; then
        printf 'dry-run creo events.tsv indebidamente.\n' >&2
        return 1
    fi
    if [[ -d "${dry_var}/state" ]] && [[ -n "$(find "${dry_var}/state" -mindepth 1 -print -quit)" ]]; then
        printf 'dry-run escribio archivos en state_dir indebidamente.\n' >&2
        return 1
    fi
}

# 09. Escenario full real: 3 archivos, 8 eventos en events.tsv, 7 alertas en alerts.log e ignora 10.0.0.15.
test_09_full_real_run() {
    local full_logs="${TEST_TMPDIR}/logs_full"
    local full_var="${TEST_TMPDIR}/var_full"
    local json_out

    json_out="$(bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$full_logs" \
        --var-dir "$full_var" \
        --lock-file "${TEST_TMPDIR}/full.lock" \
        --no-syslog --json --quiet)"

    assert_eq "3" "$(json_int "$json_out" "files_scanned")" "files_scanned full" || return 1
    assert_eq "8" "$(json_int "$json_out" "events_total")" "events_total full" || return 1
    assert_eq "7" "$(json_int "$json_out" "alerts_dispatched")" "alerts_dispatched full" || return 1
    assert_eq "0" "$(json_int "$json_out" "alerts_suppressed_cooldown")" "cooldown inicial" || return 1

    # 1 cabecera + 8 eventos = 9 lineas
    assert_eq "9" "$(count_lines "${full_var}/events.tsv")" "lineas en events.tsv" || return 1
    # 7 alertas despachadas (MEDIUM omitida por umbral HIGH)
    assert_eq "7" "$(count_lines "${full_var}/alerts.log")" "lineas en alerts.log" || return 1

    if grep -q 'HTTP_5XX_SPIKE' "${full_var}/alerts.log"; then
        printf 'alerts.log incluyo evento MEDIUM por debajo de ALERT_MIN_SEVERITY=HIGH.\n' >&2
        return 1
    fi
    if grep -q '10\.0\.0\.15' "${full_var}/events.tsv" || grep -q '10\.0\.0\.15' "${full_var}/alerts.log"; then
        printf 'La IP 10.0.0.15 (2 intentos < umbral 5) no debio generar eventos ni alertas.\n' >&2
        return 1
    fi
}

# 10. Lectura incremental: segunda ejecucion inmediata lee 0 bytes y no duplica eventos.
test_10_incremental_read() {
    local full_logs="${TEST_TMPDIR}/logs_full"
    local full_var="${TEST_TMPDIR}/var_full"
    local json_out

    json_out="$(bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$full_logs" \
        --var-dir "$full_var" \
        --lock-file "${TEST_TMPDIR}/full.lock" \
        --no-syslog --json --quiet)"

    assert_eq "0" "$(json_int "$json_out" "bytes_processed")" "bytes_processed incremental" || return 1
    assert_eq "0" "$(json_int "$json_out" "events_total")" "events_total incremental" || return 1
    assert_eq "0" "$(json_int "$json_out" "alerts_dispatched")" "alerts_dispatched incremental" || return 1
    assert_eq "9" "$(count_lines "${full_var}/events.tsv")" "sin duplicados en events.tsv" || return 1
}

# 11. Cooldown anti-tormenta: --from-start suprime las 7 alertas repetidas.
test_11_cooldown_suppression() {
    local full_logs="${TEST_TMPDIR}/logs_full"
    local full_var="${TEST_TMPDIR}/var_full"
    local json_out

    json_out="$(bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$full_logs" \
        --var-dir "$full_var" \
        --lock-file "${TEST_TMPDIR}/full.lock" \
        --cooldown 300 --from-start --no-syslog --json --quiet)"

    assert_eq "8" "$(json_int "$json_out" "events_total")" "events_total from-start" || return 1
    assert_eq "7" "$(json_int "$json_out" "alerts_suppressed_cooldown")" "alerts_suppressed_cooldown" || return 1
    assert_eq "0" "$(json_int "$json_out" "alerts_dispatched")" "alerts_dispatched bajo cooldown" || return 1
    assert_eq "7" "$(count_lines "${full_var}/alerts.log")" "alerts.log sin duplicados" || return 1
}

# 12. Rotacion de logs: detecta cambio de inodo y alerta por 198.51.100.99.
test_12_log_rotation() {
    local full_logs="${TEST_TMPDIR}/logs_full"
    local full_var="${TEST_TMPDIR}/var_full"
    local json_out bytes

    bash "${PROJECT_ROOT}/bin/log_simulator.sh" -d "$full_logs" -s rotate --quiet

    json_out="$(bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$full_logs" \
        --var-dir "$full_var" \
        --lock-file "${TEST_TMPDIR}/full.lock" \
        --no-syslog --json --quiet)"

    bytes="$(json_int "$json_out" "bytes_processed")"
    if [[ -z "$bytes" ]] || (( bytes <= 0 )); then
        printf 'No se procesaron bytes tras la rotacion de auth.log (bytes=%s).\n' "${bytes:-0}" >&2
        return 1
    fi
    assert_eq "1" "$(json_int "$json_out" "events_total")" "events_total tras rotate" || return 1
    assert_eq "1" "$(json_int "$json_out" "alerts_dispatched")" "alerts_dispatched tras rotate" || return 1

    if ! grep -q 'SSH_BRUTEFORCE|auth\.log|198\.51\.100\.99' "${full_var}/alerts.log"; then
        printf 'No se registro alerta SSH_BRUTEFORCE para 198.51.100.99 tras la rotacion.\n' >&2
        return 1
    fi
}

# 13. Prevencion de concurrencia: archivo lock ocupado provoca salida controlada E_LOCK (6).
test_13_concurrency_lock() {
    local lock_file="${TEST_TMPDIR}/busy.lock"
    local full_logs="${TEST_TMPDIR}/logs_full"
    local full_var="${TEST_TMPDIR}/var_full"
    local waited=0
    local rc=0

    flock -x "$lock_file" sleep 15 &
    LOCK_HOLDER_PID="$!"

    while flock -n "$lock_file" true 2>/dev/null; do
        waited=$(( waited + 1 ))
        if (( waited >= 30 )); then
            printf 'No se logro adquirir el bloqueo de prueba en segundo plano.\n' >&2
            return 1
        fi
        sleep 0.1
    done

    bash "${PROJECT_ROOT}/bin/log_monitor.sh" \
        --log-dir "$full_logs" \
        --var-dir "$full_var" \
        --lock-file "$lock_file" \
        --no-syslog --quiet >/dev/null 2>&1 || rc=$?

    kill "$LOCK_HOLDER_PID" 2>/dev/null || true
    wait "$LOCK_HOLDER_PID" 2>/dev/null || true
    LOCK_HOLDER_PID=""

    assert_eq "6" "$rc" "codigo de salida E_LOCK por concurrencia" || return 1
}

# 14. log_alert.sh independiente por pipe: tolera linea malformada y procesa linea valida.
test_14_log_alert_pipe() {
    local alert_state="${TEST_TMPDIR}/pipe_state"
    local alert_file="${TEST_TMPDIR}/pipe_alerts.log"
    local json_out

    json_out="$(printf '%s\n%s\n' \
        "linea_corrupta_sin_delimitadores" \
        "2026-12-03T12:00:00+0000|CRITICAL|SSH_BRUTEFORCE|auth.log|203.0.113.88|7|Ataque SSH de prueba|Failed password for root from 203.0.113.88" \
        | bash "${PROJECT_ROOT}/bin/log_alert.sh" \
            --state-dir "$alert_state" \
            --alerts-file "$alert_file" \
            --cooldown 60 \
            --min-severity HIGH \
            --no-syslog \
            --summary-json \
            --quiet 2>/dev/null)"

    assert_eq "2" "$(json_int "$json_out" "total")" "total pipe" || return 1
    assert_eq "1" "$(json_int "$json_out" "valid")" "valid pipe" || return 1
    assert_eq "1" "$(json_int "$json_out" "malformed")" "malformed pipe" || return 1
    assert_eq "1" "$(json_int "$json_out" "dispatched")" "dispatched pipe" || return 1
    assert_eq "1" "$(count_lines "$alert_file")" "lineas en pipe_alerts.log" || return 1

    if ! grep -q '203\.0\.113\.88' "$alert_file"; then
        printf 'La alerta valida no fue registrada en %s.\n' "$alert_file" >&2
        return 1
    fi
}

# 15. log_report.sh: genera txt, md y html, escapa <script> en HTML y tolera events.tsv vacio.
test_15_log_report_formats() {
    local xss_tsv="${TEST_TMPDIR}/events_xss.tsv"
    local empty_tsv="${TEST_TMPDIR}/events_empty.tsv"
    local out_txt="${TEST_TMPDIR}/report.txt"
    local out_md="${TEST_TMPDIR}/report.md"
    local out_html="${TEST_TMPDIR}/report.html"
    local out_empty_html="${TEST_TMPDIR}/report_empty.html"

    cp -- "${TEST_TMPDIR}/var_full/events.tsv" "$xss_tsv"
    printf '2026-12-03T12:15:00+0000\tHIGH\tXSS_TEST\tauth.log\t<script>evil()</script>\t2\tPrueba <script>alert(1)</script>\t<script>alert("xss")</script>\n' >> "$xss_tsv"
    printf 'timestamp\tseverity\trule_id\tsource\tentity\tcount\tdescription\tsample\n' > "$empty_tsv"

    bash "${PROJECT_ROOT}/bin/log_report.sh" --input "$xss_tsv" --format txt --output "$out_txt" --quiet >/dev/null
    bash "${PROJECT_ROOT}/bin/log_report.sh" --input "$xss_tsv" --format md --output "$out_md" --quiet >/dev/null
    bash "${PROJECT_ROOT}/bin/log_report.sh" --input "$xss_tsv" --format html --output "$out_html" --quiet >/dev/null
    bash "${PROJECT_ROOT}/bin/log_report.sh" --input "$empty_tsv" --format html --output "$out_empty_html" --quiet >/dev/null

    if [[ ! -s "$out_txt" ]] || ! grep -q 'INFORME DE MONITOREO DE LOGS' "$out_txt"; then
        printf 'Reporte TXT invalido o vacio.\n' >&2
        return 1
    fi
    if [[ ! -s "$out_md" ]] || ! grep -q '^# Informe de monitoreo de logs' "$out_md"; then
        printf 'Reporte Markdown invalido o vacio.\n' >&2
        return 1
    fi
    if [[ ! -s "$out_html" ]] || ! grep -q '<!DOCTYPE html>' "$out_html"; then
        printf 'Reporte HTML invalido o vacio.\n' >&2
        return 1
    fi
    if grep -q '<script>' "$out_html"; then
        printf 'El reporte HTML contiene etiqueta <script> sin escapar.\n' >&2
        return 1
    fi
    if ! grep -q '&lt;script&gt;' "$out_html"; then
        printf 'El reporte HTML no contiene el contenido escapado esperado (&lt;script&gt;).\n' >&2
        return 1
    fi
    if [[ ! -s "$out_empty_html" ]] || ! grep -q 'Sin eventos criticos en el periodo analizado.' "$out_empty_html"; then
        printf 'El reporte HTML con events.tsv vacio no mostro el estado esperado.\n' >&2
        return 1
    fi
}

# 16. log_setup.sh --check y --install-systemd --dry-run responden de forma controlada.
test_16_log_setup_check_and_dry_run() {
    local check_out dry_out

    check_out="$(bash "${PROJECT_ROOT}/bin/log_setup.sh" --check 2>&1)"
    if ! grep -q 'Resultado: 0 error(es)' <<< "$check_out"; then
        printf 'log_setup.sh --check reporto errores:\n%s\n' "$check_out" >&2
        return 1
    fi

    dry_out="$(bash "${PROJECT_ROOT}/bin/log_setup.sh" --install-systemd --dry-run 2>&1)"
    if ! grep -q '\[SIMULACION\]' <<< "$dry_out"; then
        printf 'log_setup.sh --install-systemd --dry-run no mostro salida de simulacion.\n' >&2
        return 1
    fi
    if ! grep -q 'debian-log-monitor.service' <<< "$dry_out" || ! grep -q 'debian-log-report.timer' <<< "$dry_out"; then
        printf 'log_setup.sh --install-systemd --dry-run no incluyo las unidades systemd esperadas.\n' >&2
        return 1
    fi
}

main() {
    init_test_env

    printf '============================================================\n'
    printf 'Suite de pruebas automatizadas: debian-log-monitor\n'
    printf '============================================================\n'

    run_test "Sintaxis Bash (bash -n) en lib, bin y tests" test_01_bash_syntax
    run_test "Finales de linea LF en scripts, configuracion y deploy" test_02_lf_line_endings
    run_test "Validacion negativa: flags invalidas devuelven E_USAGE (2)" test_03_invalid_flags
    run_test "Validacion negativa: config faltante o inyeccion de comandos" test_04_invalid_config
    run_test "Validacion negativa: regex invalida en rules.conf devuelve E_CONFIG (4)" test_05_invalid_rules_regex
    run_test "Validacion negativa: directorio de logs vacio devuelve E_IO (7)" test_06_empty_log_dir
    run_test "Escenario clean: 0 eventos, 0 alertas, salida 0" test_07_clean_scenario
    run_test "Escenario full en --dry-run --json: 8 eventos sin modificar estado" test_08_full_dry_run
    run_test "Escenario full real: 8 eventos, 7 alertas, ignora IP 10.0.0.15" test_09_full_real_run
    run_test "Lectura incremental: 0 bytes y 0 duplicados en segunda ejecucion" test_10_incremental_read
    run_test "Cooldown anti-tormenta: --from-start suprime 7 alertas repetidas" test_11_cooldown_suppression
    run_test "Rotacion de logs: cambio de inodo y alerta para 198.51.100.99" test_12_log_rotation
    run_test "Prevencion de concurrencia: bloqueo activo devuelve E_LOCK (6)" test_13_concurrency_lock
    run_test "log_alert.sh por pipe: tolera linea malformada y procesa valida" test_14_log_alert_pipe
    run_test "log_report.sh: formatos txt/md/html, escape XSS y TSV vacio" test_15_log_report_formats
    run_test "log_setup.sh: --check y --install-systemd --dry-run" test_16_log_setup_check_and_dry_run

    local end_time elapsed
    end_time="$(date '+%s')"
    elapsed=$(( end_time - START_TIME ))

    printf '============================================================\n'
    printf 'Resumen final: total=%d aprobadas=%d fallidas=%d tiempo=%ds\n' \
        "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$elapsed"
    printf '============================================================\n'

    if (( TESTS_FAILED > 0 )); then
        exit 1
    fi
    exit 0
}

main "$@"
