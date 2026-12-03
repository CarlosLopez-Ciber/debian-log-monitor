# shellcheck shell=bash
# Libreria de lectura incremental de logs, deteccion con sed/awk y filtrado por glob.

[[ -n "${_DLM_PARSER_LOADED:-}" ]] && return 0
readonly _DLM_PARSER_LOADED=1

if [[ -z "${_DLM_COMMON_LOADED:-}" ]]; then
    # shellcheck source=lib/common.sh
    source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
fi

# Genera una clave segura y determinista para el archivo de estado de un log.
state_key_for_file() {
    local file_path="${1:-}"
    local base hash

    base="$(basename -- "$file_path" | sed 's/[^A-Za-z0-9._-]/_/g')"
    hash="$(printf '%s' "$file_path" | cksum | awk '{print $1}')"
    printf '%s_%s\n' "$base" "$hash"
}

# Devuelve el numero de inodo actual de un archivo.
get_file_inode() {
    local file_path="${1:-}"
    stat -c '%i' -- "$file_path"
}

# Devuelve el tamano en bytes de un archivo.
get_file_size() {
    local file_path="${1:-}"
    stat -c '%s' -- "$file_path"
}

# Extrae solo los bytes nuevos de un archivo de log y maneja rotacion o truncamiento.
read_incremental_chunk() {
    local file_path="${1:-}"
    local state_dir="${2:-}"
    local out_file="${3:-}"
    local from_start="${4:-false}"
    local dry_run="${5:-false}"

    if [[ -z "$file_path" || -z "$state_dir" || -z "$out_file" ]]; then
        log_error "Parametros incompletos en read_incremental_chunk."
        return "${E_USAGE}"
    fi

    if [[ ! -r "$file_path" ]]; then
        log_error "No se puede leer el archivo de log: ${file_path}"
        return "${E_PERM}"
    fi

    local key state_file curr_inode curr_size
    local prev_inode=""
    local offset=0

    key="$(state_key_for_file "$file_path")"
    state_file="${state_dir}/${key}.state"
    curr_inode="$(get_file_inode "$file_path")" || return "${E_IO}"
    curr_size="$(get_file_size "$file_path")" || return "${E_IO}"

    if [[ "$from_start" != "true" && -r "$state_file" ]]; then
        local raw_inode=""
        local raw_offset=""
        IFS=':' read -r raw_inode raw_offset < "$state_file" || true

        if [[ "$raw_inode" =~ ^[0-9]+$ && "$raw_offset" =~ ^[0-9]+$ ]]; then
            prev_inode="$raw_inode"
            offset="$raw_offset"
        else
            log_warn "Archivo de estado corrupto (${state_file}); se reinicia lectura desde el inicio."
            prev_inode=""
            offset=0
        fi

        if [[ -n "$prev_inode" ]]; then
            if [[ "$prev_inode" != "$curr_inode" ]]; then
                log_info "Rotacion detectada en ${file_path} (inodo ${prev_inode} -> ${curr_inode}). Lectura reiniciada desde el byte 0."
                offset=0
            elif (( curr_size < offset )); then
                log_info "Truncamiento detectado en ${file_path} (tamano ${curr_size} < offset ${offset}). Lectura reiniciada desde el byte 0."
                offset=0
            fi
        fi
    fi

    if (( curr_size == offset )); then
        : > "$out_file"
    else
        if ! tail -c "+$((offset + 1))" -- "$file_path" > "$out_file"; then
            log_error "Fallo al extraer bloque incremental de ${file_path}."
            return "${E_IO}"
        fi
    fi

    if [[ "$dry_run" != "true" ]]; then
        if [[ ! -d "$state_dir" ]]; then
            mkdir -p -- "$state_dir" || return "${E_PERM}"
        fi

        local tmp_state
        tmp_state="$(mktemp "${state_dir}/.${key}.state.XXXXXX")" || return "${E_IO}"
        if ! printf '%s:%s\n' "$curr_inode" "$curr_size" > "$tmp_state"; then
            rm -f -- "$tmp_state" 2>/dev/null || true
            return "${E_IO}"
        fi
        if ! mv -f -- "$tmp_state" "$state_file"; then
            rm -f -- "$tmp_state" 2>/dev/null || true
            return "${E_IO}"
        fi
    fi

    return "${E_OK}"
}

# Normaliza un fragmento con sed y aplica una regla con awk compatible con mawk y gawk.
# Salida por cada entidad que alcanza el umbral:
# SEVERITY|RULE_ID|SOURCE_NAME|ENTITY|COUNT|DESCRIPTION|SAMPLE_LINE
match_rule_on_chunk() {
    local chunk_file="${1:-}"
    local source_name="${2:-}"
    local rule_id="${3:-}"
    local severity="${4:-}"
    local threshold="${5:-1}"
    local extract_mode="${6:-none}"
    local regex="${7:-}"
    local description="${8:-}"

    if [[ -z "$chunk_file" || ! -f "$chunk_file" || ! -s "$chunk_file" ]]; then
        return "${E_OK}"
    fi

    local esc=$'\033'
    local cr=$'\r'

    sed -e "s/${cr}//g" -e "s/${esc}\[[0-9;]*[[:alpha:]]//g" -- "$chunk_file" | \
        DLM_AWK_REGEX="$regex" \
        DLM_AWK_DESC="$description" \
        awk \
            -v source_name="$source_name" \
            -v rule_id="$rule_id" \
            -v severity="$severity" \
            -v threshold="$threshold" \
            -v extract_mode="$extract_mode" \
            '
            BEGIN {
                regex = ENVIRON["DLM_AWK_REGEX"]
                description = ENVIRON["DLM_AWK_DESC"]
                min_count = threshold + 0
            }
            {
                line = $0
                if (line !~ regex) {
                    next
                }

                entity = "sistema"

                if (extract_mode == "ip") {
                    if (match(line, /[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?/)) {
                        entity = substr(line, RSTART, RLENGTH)
                    } else {
                        entity = "sin_ip"
                    }
                } else if (extract_mode == "user") {
                    if (match(line, /(^|[[:space:]])user=[A-Za-z0-9._-]+/)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        sub(/^[[:space:]]*user=/, "", tmp)
                        entity = tmp
                    } else if (match(line, /for (invalid user )?[A-Za-z0-9._-]+/)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        sub(/^for (invalid user )?/, "", tmp)
                        entity = tmp
                    } else if (match(line, /sudo:[[:space:]]+[A-Za-z0-9._-]+[[:space:]]*:/)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        sub(/^sudo:[[:space:]]+/, "", tmp)
                        sub(/[[:space:]]*:$/, "", tmp)
                        entity = tmp
                    } else if (match(line, /USER=[A-Za-z0-9._-]+/)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        sub(/^USER=/, "", tmp)
                        entity = tmp
                    } else if (match(line, /(^|[[:space:]])user[[:space:]]+[A-Za-z0-9._-]+/)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        sub(/^[[:space:]]*user[[:space:]]+/, "", tmp)
                        entity = (tmp != "NOT" ? tmp : "sin_usuario")
                    } else {
                        entity = "sin_usuario"
                    }
                } else if (extract_mode == "unit") {
                    if (match(line, /[A-Za-z0-9_.@-]+\.service/)) {
                        entity = substr(line, RSTART, RLENGTH)
                    } else if (match(line, /Failed to start [^.]+\./)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        sub(/^Failed to start /, "", tmp)
                        sub(/\.$/, "", tmp)
                        entity = tmp
                    } else if (NF >= 5) {
                        tmp = $5
                        sub(/\[[0-9]+\]:?$/, "", tmp)
                        sub(/:$/, "", tmp)
                        entity = (tmp != "" ? tmp : "sin_unidad")
                    } else {
                        entity = "sin_unidad"
                    }
                } else if (extract_mode == "status") {
                    if (match(line, /"[[:space:]]+5[0-9][0-9]([[:space:]]|$)/)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        if (match(tmp, /5[0-9][0-9]/)) {
                            entity = substr(tmp, RSTART, RLENGTH)
                        } else {
                            entity = "5xx"
                        }
                    } else if (match(line, /(^|[[:space:]])5[0-9][0-9]([[:space:]]|$)/)) {
                        tmp = substr(line, RSTART, RLENGTH)
                        if (match(tmp, /5[0-9][0-9]/)) {
                            entity = substr(tmp, RSTART, RLENGTH)
                        } else {
                            entity = "5xx"
                        }
                    } else {
                        entity = "5xx"
                    }
                } else {
                    entity = "sistema"
                }

                counts[entity]++
                samples[entity] = line
            }
            END {
                for (entity in counts) {
                    if (counts[entity] >= min_count) {
                        clean_src = source_name
                        gsub(/[|\t\r\n]/, " ", clean_src)
                        clean_ent = entity
                        gsub(/[|\t\r\n]/, " ", clean_ent)
                        clean_desc = description
                        gsub(/[|\t\r\n]/, " ", clean_desc)
                        clean_sample = samples[entity]
                        gsub(/[|\t\r\n]/, " ", clean_sample)
                        printf "%s|%s|%s|%s|%d|%s|%s\n", severity, rule_id, clean_src, clean_ent, counts[entity], clean_desc, clean_sample
                    }
                }
            }
            '
}

# Evalua si el nombre base de un archivo coincide con un patron glob de regla.
source_matches_glob() {
    local base_name="${1:-}"
    local source_glob="${2:-}"

    if [[ -z "$base_name" || -z "$source_glob" ]]; then
        return 1
    fi

    # shellcheck disable=SC2254
    case "$base_name" in
        $source_glob)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}
