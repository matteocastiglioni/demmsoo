#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni

set -Eeuo pipefail

SELF_NAME="${0##*/}"
# Replaced by build.sh with the release tag (or a git describe string).
DEMMSOO_VERSION='dev'
# Set by the global --quiet option: informational messages are suppressed,
# errors and warnings are still printed.
DEMMSOO_QUIET=false

info() {
    if [[ $DEMMSOO_QUIET != true ]]; then
        printf 'demmsoo: %s\n' "$*"
    fi
}

error_code() {
    local code="$1"
    shift
    printf 'demmsoo: %s\n' "$*" >&2
    exit "$code"
}

error() {
    error_code 1 "$@"
}

usage_error() {
    error_code 2 "$@"
}

approval_error() {
    error_code 3 "$@"
}

docker_error() {
    error_code 4 "$@"
}

require_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        docker_error 'docker not found in PATH. Install Docker Engine 24.0 or newer.'
    fi
}

# Escape a string for a JSON double-quoted value. Control characters are
# emitted as \uXXXX so the output is always valid JSON.
json_escape() {
    local value="$1" out='' char code i
    local LC_ALL=C
    for ((i = 0; i < ${#value}; i++)); do
        char="${value:i:1}"
        if [[ $char == $'\\' ]]; then
            out+=$'\\\\'
        elif [[ $char == '"' ]]; then
            out+='\"'
        elif [[ $char == $'\n' ]]; then
            out+='\n'
        elif [[ $char == $'\r' ]]; then
            out+='\r'
        elif [[ $char == $'\t' ]]; then
            out+='\t'
        else
            printf -v code '%d' "'$char"
            if ((code < 32)); then
                printf -v char '\\u%04x' "$code"
            fi
            out+="$char"
        fi
    done
    printf '%s' "$out"
}

json_string_or_null() {
    if [[ -n $1 ]]; then
        printf '"%s"' "$(json_escape "$1")"
    else
        printf 'null'
    fi
}

# Quote a string for a POSIX shell, so a printed command can be pasted.
shell_quote() {
    printf "'%s'" "${1//\'/\'\\\'\'}"
}

SELF_PATH="${0%/*}"
if [[ $SELF_PATH == "$0" ]]; then
    SELF_PATH='.'
fi

registry_path=''
for registry_candidate in "$SELF_PATH/.demmsoo-tools.sh" "$SELF_PATH/tools/all-tools.sh"; do
    if [[ -f $registry_candidate ]]; then
        registry_path="$registry_candidate"
        break
    fi
done
if [[ -z $registry_path ]]; then
    error 'tool registry not found. Run build.sh to install or repair the environment.'
fi
# shellcheck disable=SC1090
source "$registry_path"

# ---------------------------------------------------------------------------
# Configuration: global config -> project manifest -> project config -> lockfile
#
# Precedence (lower to higher):
#   registry definition
#     -> global config overrides (~/.config/demmsoo/config.sh, user-owned,
#        always trusted)
#     -> project manifest (.demmsoo.ini, declarative data, no trust needed)
#     -> project config (.demmsoo.sh, executable code, trusted only after
#        "demmsoo allow")
#     -> lockfile pins (.demmsoo.lock, generated data, no trust needed)
#
# .demmsoo.sh is sourced only when the digest of its content is approved for
# its directory (direnv-style approval). Any edit changes the digest and
# requires a new "demmsoo allow". The manifest and the lockfile are parsed as
# data (never executed), so they are safe to commit and use in CI.
# ---------------------------------------------------------------------------

DEMMSOO_GLOBAL_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/demmsoo/config.sh"
DEMMSOO_CUSTOM_TOOLS="${XDG_CONFIG_HOME:-$HOME/.config}/demmsoo/custom-tools.ini"
DEMMSOO_TRUST_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/demmsoo/trusted"
DEMMSOO_EXTRA_TOOLS=()
PIN_SECTIONS=()
PIN_INDEX=()
DEMMSOO_CUSTOM_DEFINED=()
PROJECT_CONFIG=''
PROJECT_MANIFEST=''
PROJECT_LOCKFILE=''
PROJECT_TRUSTED=false
INI_SECTIONS=()
# Manifest sections are copied here after the manifest parse: the INI_*
# arrays are reused by the lockfile parse, so the manifest data must
# outlive it.
MANIFEST_SECTIONS=()

# Print the SHA-256 of stdin as lowercase hex. GNU coreutils (sha256sum) is
# used when available; macOS ships shasum instead.
demmsoo_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | cut -d' ' -f1
    else
        error 'sha256sum or shasum is required to compute digests.'
    fi
}

demmsoo_digest() {
    demmsoo_sha256 <"$1"
}

demmsoo_trust_store_file() {
    local dir="$1"
    printf '%s/%s' "$DEMMSOO_TRUST_DIR" "$(printf '%s' "$dir" | demmsoo_sha256)"
}

demmsoo_dir_is_trusted() {
    local dir="$1" digest="$2" store
    store="$(demmsoo_trust_store_file "$dir")"
    [[ -f $store ]] || return 1
    grep -Fqx "$digest" "$store"
}

demmsoo_trust_record() {
    local dir="$1" file="$2" digest store
    digest="$(demmsoo_digest "$file")" || return 0
    store="$(demmsoo_trust_store_file "$dir")"
    mkdir -p "$DEMMSOO_TRUST_DIR"
    if [[ -f $store ]] && grep -Fqx "$digest" "$store"; then
        return 0
    fi
    printf '%s\n' "$digest" >>"$store"
}

demmsoo_register_tool() {
    local name="$1"
    [[ -n $name ]] || error 'demmsoo_register_tool requires a tool name.'
    DEMMSOO_EXTRA_TOOLS+=("$name")
}

demmsoo_all_tools() {
    # The registry scan picks up every declared demmsoo_tool_* function,
    # including custom tools and project tools, so duplicates against
    # DEMMSOO_EXTRA_TOOLS are dropped here.
    local name
    local -A seen=()
    for name in $(demmsoo_registry_tools); do
        if [[ -n ${seen[$name]+x} ]]; then
            continue
        fi
        seen[$name]=1
        printf '%s\n' "$name"
    done
    for name in "${DEMMSOO_EXTRA_TOOLS[@]}"; do
        if [[ -n ${seen[$name]+x} ]]; then
            continue
        fi
        seen[$name]=1
        printf '%s\n' "$name"
    done
}

demmsoo_find_project_config() {
    local dir="$PWD" candidate
    while true; do
        candidate="$dir/.demmsoo.sh"
        if [[ -f $candidate ]]; then
            PROJECT_CONFIG="$candidate"
            return 0
        fi
        if [[ $dir == '/' ]]; then
            return 1
        fi
        dir="$(dirname "$dir")"
    done
}

demmsoo_find_project_manifest() {
    local dir="$PWD" candidate
    while true; do
        candidate="$dir/.demmsoo.ini"
        if [[ -f $candidate ]]; then
            PROJECT_MANIFEST="$candidate"
            return 0
        fi
        if [[ $dir == '/' ]]; then
            return 1
        fi
        dir="$(dirname "$dir")"
    done
}

demmsoo_find_project_lockfile() {
    local dir="$PWD" candidate
    while true; do
        candidate="$dir/.demmsoo.lock"
        if [[ -f $candidate ]]; then
            PROJECT_LOCKFILE="$candidate"
            return 0
        fi
        if [[ $dir == '/' ]]; then
            return 1
        fi
        dir="$(dirname "$dir")"
    done
}

# Parse an INI-like demmsoo file (manifest or lockfile) into parallel arrays.
#
# Format (data only, never executed):
#   [section]           section name: a tool command (e.g. [php]) or the
#                       special [project] section
#   key = value         single value (image, entrypoint, user, ...)
#   key[] = value       appends to a list (env, mounts, run, ...)
#
# Rules: '#' and ';' start a comment; values are taken verbatim (no quoting,
# no escapes); unknown keys are an error, so typos never pass silently.
#
# Output:
#   INI_SECTIONS        array of section names, in order of first appearance
#   INI_KEYS_<n>        array of keys for the n-th section (1-based)
#   INI_VALUES_<n>      array of values for the n-th section (same indexes)
demmsoo_parse_ini() {
    local file="$1" line section='' index=0 key value trimmed
    local -a sections=()

    INI_SECTIONS=()
    # The positional arrays of a previous parse would otherwise accumulate
    # keys of the new file: every start wipes the numbered slots of the
    # previous run by resetting them when each section is first seen.
    while IFS= read -r line || [[ -n $line ]]; do
        # Strip comments: a '#' or ';' at the start of the line, or after
        # whitespace, starts a comment. Values are taken verbatim otherwise.
        trimmed="${line%%"${line%%[![:space:]]*}"}"
        case "$trimmed" in
        '#'* | ';'*) continue ;;
        esac
        trimmed="${line%%[[:space:]]#*}"
        trimmed="${trimmed%%[[:space:]];*}"
        trimmed="${trimmed##"${trimmed%%[![:space:]]*}"}"
        trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
        [[ -n $trimmed ]] || continue

        if [[ $trimmed == '['*']' ]]; then
            section="${trimmed:1:${#trimmed}-2}"
            section="${section%%[[:space:]]*}"
            [[ -n $section ]] || error "empty section name in $file."
            for ((index = 0; index < ${#sections[@]}; index++)); do
                [[ ${sections[index]} == "$section" ]] && break
            done
            if ((index == ${#sections[@]})); then
                sections+=("$section")
                # Reset instead of plain declare: the numbered slot may
                # still hold the keys of a previous parse of another file.
                declare -g -a "INI_KEYS_${#sections[@]}=()"
                declare -g -a "INI_VALUES_${#sections[@]}=()"
                eval "INI_KEYS_${#sections[@]}=()"
                eval "INI_VALUES_${#sections[@]}=()"
            fi
            continue
        fi

        [[ -n $section ]] || error "key outside a section in $file: $line"
        if [[ $trimmed == *'[] ='* || $trimmed == *'[]='* ]]; then
            key="${trimmed%%[]*}"
            key="${key//[[:space:]]/}"
            value="${trimmed#*=}"
            value="${value##"${value%%[![:space:]]*}"}"
        else
            [[ $trimmed == *=* ]] || error "invalid line in $file (expected 'key = value'): $line"
            key="${trimmed%%=*}"
            key="${key%"${key##*[![:space:]]}"}"
            key="${key//[[:space:]]/}"
            value="${trimmed#*=}"
            value="${value##"${value%%[![:space:]]*}"}"
        fi
        [[ -n $key ]] || error "empty key in $file: $line"

        for ((index = 0; index < ${#sections[@]}; index++)); do
            [[ ${sections[index]} == "$section" ]] && break
        done
        local -n keys="INI_KEYS_$((index + 1))"
        local -n values="INI_VALUES_$((index + 1))"
        keys+=("$key")
        values+=("$value")
    done <"$file"

    INI_SECTIONS=("${sections[@]}")
}

# True when the host side of a mount spec is inside the project directory.
# Data files (.demmsoo.ini, .demmsoo.lock) may only mount paths from the
# project itself: a malicious repository must not be able to mount host
# paths such as ~/.ssh into the container.
demmsoo_mount_is_project_local() {
    local mount="$1" project_dir="$2" source resolved_project resolved_source
    source="${mount%%:*}"
    # A bare name (no slash, no leading dot) is a named volume, not a host
    # path: docker creates it, so it cannot expose host files.
    if [[ $source != */* && $source != .* ]]; then
        return 0
    fi
    resolved_project="$(cd -- "$project_dir" 2>/dev/null && pwd -P)" || return 1
    # A relative source is resolved against the project directory, not the
    # current directory, so the check does not depend on where the command
    # runs from.
    if [[ $source != /* ]]; then
        source="$resolved_project/$source"
    fi
    resolved_source="$source"
    if command -v realpath >/dev/null 2>&1; then
        resolved_source="$(realpath -m -- "$source" 2>/dev/null || printf '%s' "$source")"
    elif command -v readlink >/dev/null 2>&1; then
        resolved_source="$(readlink -f -- "$source" 2>/dev/null || printf '%s' "$source")"
    fi
    [[ $resolved_source == "$resolved_project" || $resolved_source == "$resolved_project"/* ]]
}

# Apply one parsed INI section to the current tool state. Only declarative
# fields are accepted; hooks and run instructions are not available in data
# files (they are code, and belong to .demmsoo.sh).
demmsoo_apply_ini_section() {
    # An optional third argument selects the array prefix. Values loaded
    # from the custom-tools file are copied into PIN_KEYS_n / PIN_VALUES_n
    # because the INI_* arrays are reused by every later parse.
    local section="$1" prefix="${3:-INI}"
    # Namerefs to dynamically named arrays: ShellCheck cannot follow them.
    # shellcheck disable=SC2178
    local -n keys="${prefix}_KEYS_$2"
    # shellcheck disable=SC2178
    local -n values="${prefix}_VALUES_$2"
    local index key value

    for ((index = 0; index < ${#keys[@]}; index++)); do
        key="${keys[index]}"
        value="${values[index]}"
        case "$key" in
        image)
            # Same validation as demmsoo run --image: the value goes to docker
            # verbatim, so it must not be able to inject docker flags.
            [[ $value =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]*$ ]] || error "invalid image '$value' in [$section]."
            TOOL_IMAGE="$value"
            ;;
        container_command) TOOL_CONTAINER_COMMAND="$value" ;;
        entrypoint)
            [[ $value =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || error "invalid entrypoint '$value' in [$section]."
            TOOL_ENTRYPOINT="$value"
            ;;
        user)
            [[ $value == 'host' || $value == 'root' ]] || error "invalid user '$value' for $section (expected host or root)."
            TOOL_USER="$value"
            ;;
        env) TOOL_ENV+=("$value") ;;
        mounts)
            # Data files are untrusted: only a mount whose host side is
            # inside the project directory is allowed. The user-owned
            # custom-tools file (prefix PIN) keeps its full reach.
            if [[ $prefix != 'PIN' ]]; then
                local project_dir
                if [[ -n $PROJECT_MANIFEST ]]; then
                    project_dir="$(dirname -- "$PROJECT_MANIFEST")"
                elif [[ -n $PROJECT_LOCKFILE ]]; then
                    project_dir="$(dirname -- "$PROJECT_LOCKFILE")"
                else
                    project_dir="$PWD"
                fi
                demmsoo_mount_is_project_local "$value" "$project_dir" || error "mount '$value' in [$section] is outside the project directory."
            fi
            TOOL_MOUNTS+=("$value")
            ;;
        cache_name)
            # The value becomes a single path component under
            # ~/.cache/demmsoo: reject separators and traversal so a data
            # file cannot mount an arbitrary host path.
            [[ $value =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || error "invalid cache_name '$value' in [$section]."
            TOOL_CACHE_NAME="$value"
            ;;
        cache_mount) TOOL_CACHE_MOUNT="$value" ;;
        cache_env) TOOL_CACHE_ENV+=("$value") ;;
        server_trigger) TOOL_SERVER_TRIGGER="$value" ;;
        server_engine)
            [[ $value == 'endpoint' || $value == '' ]] || error "invalid server_engine '$value' for $section (expected endpoint)."
            TOOL_SERVER_ENGINE="$value"
            ;;
        server_adapters) TOOL_SERVER_ADAPTERS+=("$value") ;;
        commands) TOOL_COMMANDS+=("$value") ;;
        *) error "unknown key '$key' in [$section] (declarative files support: image, container_command, commands, entrypoint, user, env, mounts, cache_name, cache_mount, cache_env, server_trigger, server_engine, server_adapters)." ;;
        esac
    done
}

# Apply the [project] section of the manifest: extra tool registrations.
demmsoo_apply_manifest_project() {
    local index key value
    # shellcheck disable=SC2178
    local -n keys="INI_KEYS_$1"
    # shellcheck disable=SC2178
    local -n values="INI_VALUES_$1"

    for ((index = 0; index < ${#keys[@]}; index++)); do
        key="${keys[index]}"
        value="${values[index]}"
        case "$key" in
        tools) demmsoo_register_tool "$value" ;;
        *) error "unknown key '$key' in [project] (supported: tools)." ;;
        esac
    done
}

# Custom tools: definitions written by "demmsoo add NAME:IMAGE" into
# ~/.config/demmsoo/custom-tools.ini. The file is INI data in the same format
# as the lockfile, parsed and never executed. Each section defines a
# demmsoo_tool_<name> function whose body replays the stored fields; the
# name of the function comes from the section, not from user free text, and
# the values are validated the same way .demmsoo.ini values are.
load_custom_tools() {
    [[ -f $DEMMSOO_CUSTOM_TOOLS ]] || return 0
    demmsoo_parse_ini "$DEMMSOO_CUSTOM_TOOLS"
    local index section pin function_definition
    for ((index = 0; index < ${#INI_SECTIONS[@]}; index++)); do
        section="${INI_SECTIONS[index]}"
        [[ $section =~ ^[a-z][a-z0-9_-]*$ ]] || continue
        DEMMSOO_CUSTOM_DEFINED+=("$section")
        # The section data must outlive this parse: the INI_* arrays are
        # reused by every later parse, so the values are copied into the
        # private PIN_* arrays.
        pin=$((index + 1))
        PIN_SECTIONS+=("$section")
        PIN_INDEX+=("$pin")
        # shellcheck disable=SC1087
        eval "PIN_KEYS_$pin=(\"\${INI_KEYS_$pin[@]}\")"
        # shellcheck disable=SC1087
        eval "PIN_VALUES_$pin=(\"\${INI_VALUES_$pin[@]}\")"
        # A section for a tool that already has a definition (registry or
        # project) is a pin: keep the base definition (hooks, adapters, ...)
        # and apply the stored fields on top. A section for an unknown tool
        # defines a custom tool from scratch.
        if declare -F "demmsoo_tool_${section}" >/dev/null &&
            ! declare -f "demmsoo_tool_${section}" | grep -Fq 'demmsoo_replay_custom'; then
            if ! declare -F "demmsoo_base_tool_${section}" >/dev/null; then
                function_definition="$(declare -f "demmsoo_tool_${section}")"
                function_definition="${function_definition/demmsoo_tool_${section}/demmsoo_base_tool_${section}}"
                eval "$function_definition"
            fi
            eval "demmsoo_tool_${section}() { demmsoo_base_tool_${section} \"\$@\"; demmsoo_apply_pin_section '$section'; }"
        else
            eval "demmsoo_tool_${section}() { demmsoo_replay_custom '$section' \"\$@\"; }"
        fi
    done
    INI_SECTIONS=()
}

# Apply the stored fields of one custom-tools section to the current TOOL_*
# state. Used by the pin wrapper (on top of the base definition) and by the
# custom replay (after resetting the fields).
demmsoo_apply_pin_section() {
    local tool="$1" position
    for position in "${!PIN_INDEX[@]}"; do
        if [[ ${PIN_SECTIONS[position]} == "$tool" ]]; then
            demmsoo_apply_ini_section "$tool" "${PIN_INDEX[position]}" 'PIN'
            return 0
        fi
    done
    return 0
}

# Replay one custom definition: called as the body of the generated
# demmsoo_tool_<name> function.
demmsoo_replay_custom() {
    local tool="$1"
    # The generated function carries the identity fields, then the stored
    # section applies its (possibly empty) list of overrides. Every field
    # is reset first: the function may be called after another definition.
    TOOL_NAME="$tool"
    TOOL_COMMANDS=("$tool")
    TOOL_IMAGE=''
    TOOL_CONTAINER_COMMAND=''
    TOOL_ENTRYPOINT=''
    TOOL_USER='host'
    TOOL_ENV=()
    TOOL_MOUNTS=()
    TOOL_CACHE_NAME=''
    TOOL_CACHE_MOUNT=''
    TOOL_CACHE_ENV=()
    TOOL_SERVER_TRIGGER=''
    TOOL_SERVER_ENGINE=''
    TOOL_SERVER_ADAPTERS=()
    TOOL_HOOKS=()
    TOOL_RUN=()
    demmsoo_apply_pin_section "$tool"
}

# Snapshot the current TOOL_* state of one command into the custom-tools
# file. Called by "demmsoo add" with the definition in scope. With
# "override-only" (second argument) only the fields that differ from the
# defaults are stored, for a brand-new custom tool; otherwise the full
# state is stored, for a pin of an existing tool.
custom_tool_snapshot() {
    local tool="$1" mode="${2:-full}"
    local index found='' entry key_index
    mkdir -p "$(dirname "$DEMMSOO_CUSTOM_TOOLS")"

    # The previous content is read and rendered BEFORE the new file is
    # written: a redirection on the same file would truncate it before the
    # parser could read it.
    local -a preserved=()
    if [[ -f $DEMMSOO_CUSTOM_TOOLS ]]; then
        demmsoo_parse_ini "$DEMMSOO_CUSTOM_TOOLS"
        for ((index = 0; index < ${#INI_SECTIONS[@]}; index++)); do
            if [[ ${INI_SECTIONS[index]} == "$tool" ]]; then
                found=1
                continue
            fi
            # shellcheck disable=SC2178
            local -n keys_ref="INI_KEYS_$((index + 1))"
            # shellcheck disable=SC2178
            local -n values_ref="INI_VALUES_$((index + 1))"
            preserved+=("[$(printf '%s' "${INI_SECTIONS[index]}")]")
            for ((key_index = 0; key_index < ${#keys_ref[@]}; key_index++)); do
                preserved+=("${keys_ref[key_index]} = ${values_ref[key_index]}")
            done
            preserved+=('')
        done
        INI_SECTIONS=()
    fi

    local -a lines=()
    lines+=("[$tool]")
    lines+=("image = $TOOL_IMAGE")
    # A pin of an existing tool stores only the image: the base definition
    # (hooks, adapters, cache, ...) stays in the registry and is applied by
    # the pin wrapper. A custom tool stores its full definition.
    if [[ $mode != 'pin-only' ]]; then
        # Without its own entrypoint the dispatcher passes the command args
        # verbatim, which is the right default for a generic custom image; a
        # pin of an existing tool keeps its explicit container_command.
        if [[ -n $TOOL_CONTAINER_COMMAND && ($mode != 'override-only' || $TOOL_CONTAINER_COMMAND != "$tool") ]]; then
            lines+=("container_command = $TOOL_CONTAINER_COMMAND")
        fi
        # A pinned tool may serve more than one command (python/python3): the
        # replay must rebuild the same command list.
        for entry in "${TOOL_COMMANDS[@]}"; do
            if [[ $entry != "$tool" ]]; then
                lines+=("commands[] = $entry")
            fi
        done
        if [[ -n $TOOL_ENTRYPOINT ]]; then
            lines+=("entrypoint = $TOOL_ENTRYPOINT")
        fi
        if [[ $TOOL_USER != 'host' ]]; then
            lines+=("user = $TOOL_USER")
        fi
        for entry in "${TOOL_ENV[@]}"; do
            lines+=("env[] = $entry")
        done
        for entry in "${TOOL_MOUNTS[@]}"; do
            lines+=("mounts[] = $entry")
        done
        if [[ -n $TOOL_CACHE_NAME ]]; then
            lines+=("cache_name = $TOOL_CACHE_NAME")
            lines+=("cache_mount = $TOOL_CACHE_MOUNT")
            for entry in "${TOOL_CACHE_ENV[@]}"; do
                lines+=("cache_env[] = $entry")
            done
        fi
        if [[ -n $TOOL_SERVER_TRIGGER ]]; then
            lines+=("server_trigger = $TOOL_SERVER_TRIGGER")
            lines+=("server_engine = $TOOL_SERVER_ENGINE")
        fi
        for entry in "${TOOL_SERVER_ADAPTERS[@]}"; do
            lines+=("server_adapters[] = $entry")
        done
    fi
    lines+=('')

    {
        for entry in "${preserved[@]}"; do
            printf '%s\n' "$entry"
        done
        for entry in "${lines[@]}"; do
            printf '%s\n' "$entry"
        done
    } >"$DEMMSOO_CUSTOM_TOOLS"
    [[ -n $found ]] || DEMMSOO_CUSTOM_DEFINED+=("$tool")
}

# Delete the definition of one custom tool from the custom-tools file,
# keeping every other section untouched. Called by "demmsoo remove" so a
# removed tool stops being registered (and listed) as well.
custom_tool_forget() {
    local tool="$1"
    local index key_index entry
    local -a preserved=()

    [[ -f $DEMMSOO_CUSTOM_TOOLS ]] || return 0
    demmsoo_parse_ini "$DEMMSOO_CUSTOM_TOOLS"
    for ((index = 0; index < ${#INI_SECTIONS[@]}; index++)); do
        if [[ ${INI_SECTIONS[index]} == "$tool" ]]; then
            continue
        fi
        # shellcheck disable=SC2178
        local -n keys_ref="INI_KEYS_$((index + 1))"
        # shellcheck disable=SC2178
        local -n values_ref="INI_VALUES_$((index + 1))"
        preserved+=("[${INI_SECTIONS[index]}]")
        for ((key_index = 0; key_index < ${#keys_ref[@]}; key_index++)); do
            preserved+=("${keys_ref[key_index]} = ${values_ref[key_index]}")
        done
        preserved+=('')
    done
    INI_SECTIONS=()

    if [[ ${#preserved[@]} -eq 0 ]]; then
        rm -f "$DEMMSOO_CUSTOM_TOOLS"
        return 0
    fi
    {
        for entry in "${preserved[@]}"; do
            printf '%s\n' "$entry"
        done
    } >"$DEMMSOO_CUSTOM_TOOLS"
}

load_demmsoo_config() {
    local config_dir section index

    if [[ -f $DEMMSOO_GLOBAL_CONFIG ]]; then
        # shellcheck disable=SC1090
        source "$DEMMSOO_GLOBAL_CONFIG"
    fi

    # Custom tools (data file written by "demmsoo add NAME:IMAGE"): loaded
    # before the project files, so project-level definitions and overrides
    # win over the user-level custom definitions.
    load_custom_tools

    # Manifest (.demmsoo.ini): declarative data, parsed not executed, no trust
    # needed. Applied before .demmsoo.sh so code overrides data.
    MANIFEST_SECTIONS=()
    if demmsoo_find_project_manifest; then
        demmsoo_parse_ini "$PROJECT_MANIFEST"
        MANIFEST_SECTIONS=("${INI_SECTIONS[@]}")
        for ((index = 0; index < ${#INI_SECTIONS[@]}; index++)); do
            section="${INI_SECTIONS[index]}"
            if [[ $section == 'project' ]]; then
                demmsoo_apply_manifest_project "$((index + 1))"
            fi
            # Copy the section data: the INI_* arrays are reused by the
            # lockfile parse, so the manifest sections must outlive it.
            # shellcheck disable=SC1087
            eval "MANIFEST_KEYS_$((index + 1))=(\"\${INI_KEYS_$((index + 1))[@]}\")"
            # shellcheck disable=SC1087
            eval "MANIFEST_VALUES_$((index + 1))=(\"\${INI_VALUES_$((index + 1))[@]}\")"
        done
    fi

    if demmsoo_find_project_config; then
        config_dir="$(dirname "$PROJECT_CONFIG")"
        PROJECT_LOCKFILE="$config_dir/.demmsoo.lock"
        [[ -f $PROJECT_LOCKFILE ]] || PROJECT_LOCKFILE=''

        if ! demmsoo_dir_is_trusted "$config_dir" "$(demmsoo_digest "$PROJECT_CONFIG")"; then
            printf 'demmsoo: ignoring untrusted project config %s. Approve it with "demmsoo allow".\n' "$PROJECT_CONFIG" >&2
        else
            PROJECT_TRUSTED=true
            # shellcheck disable=SC1090
            source "$PROJECT_CONFIG"
        fi
    else
        # No project config: the lockfile (if any) still applies on its own,
        # so a project can ship only generated data.
        demmsoo_find_project_lockfile || true
    fi

    # Lockfile (.demmsoo.lock): generated data, parsed not executed, no trust
    # needed. Wins over every other source (image only).
    if [[ -n $PROJECT_LOCKFILE ]]; then
        demmsoo_parse_ini "$PROJECT_LOCKFILE"
    fi
}

# Print the full help of one subcommand and exit. Shared by the -h/--help
# handling of every subcommand handler, so each command documents itself.
subcommand_usage() {
    case "$1" in
    add)
        cat <<'EOF'
Usage: demmsoo add TOOL [TOOL...]
       demmsoo add NAME:IMAGE_TAG
       demmsoo add NAME --image IMAGE

Install the commands of one or more tools as permanent shims in
~/.local/bin. If a tool uses a custom image, the image is built on first
use. The tool must be defined in the demmsoo registry. Each command
behaves like a native executable.

  demmsoo add TOOL [TOOL...]
      Install the commands of one or more registered tools.

      Example: demmsoo add jq python

  demmsoo add NAME:IMAGE_TAG
      Define a custom tool not present in the registry and install its
      command: the command name is the last segment of the image reference
      (without tag), the executable inside the container has the same
      name. The definition is saved as data in
      ~/.config/demmsoo/custom-tools.ini and survives across shells;
      "demmsoo remove NAME" deletes the definition together with the shims
      and images.

      A tag is mandatory in this form, so the image is never floating.

      Example: demmsoo add alpine/helm:3.14   (defines and installs helm)

  demmsoo add NAME --image IMAGE
      Pin an already registered tool to an image (same effect as a
      [NAME] section in .demmsoo.ini, but saved for every project), or
      define a custom tool with an image reference too complex for the
      short form (registry with port, digest).

      Example: demmsoo add python --image python:3.11-alpine

Options:
  --dry-run, -n  Show what would be installed without changing anything.
  --json         Print the plan as a JSON document (implies --dry-run).
EOF
        ;;
    list)
        cat <<'EOF'
Usage: demmsoo list [--all] [--json]

Show the tools whose shims are installed in ~/.local/bin, with their
image and commands.

Options:
  --all    Show every registered tool, including the ones that are not
           installed yet.
  --json   Print a stable JSON document instead of the text table.

Example: demmsoo list --all
EOF
        ;;
    search)
        cat <<'EOF'
Usage: demmsoo search [--json] [--plain] [--limit N] TERM

Search Docker Hub for images. Official images come first, then the most
popular ones.

Options:
  --json       Print a stable JSON document instead of the text table.
  --plain      Print one tab-separated line per result, without the table.
  --limit N    Show at most N results.

Example: demmsoo search php
EOF
        ;;
    run)
        cat <<'EOF'
Usage: demmsoo run --image IMAGE [RUN_OPTIONS] -- COMMAND [COMMAND_ARGS...]

Run a one-off command in an arbitrary image, without installing a
permanent shim.

Run options:
  --image IMAGE, -i IMAGE       Docker image to use. (Required.)
  --entrypoint EXECUTABLE       Docker --entrypoint override.
  --env KEY=VALUE, -e KEY=VALUE Environment variable, repeatable.
  --mount HOST:CONTAINER[:ro]   Extra volume, repeatable.
  --network MODE                Docker --network mode (e.g. none, host).
  --pull POLICY                 Docker --pull policy (always, missing, never).
  --user USER[:GROUP]           Run as this user instead of the host UID/GID.
  --workdir PATH                Working directory inside the container.
  --read-only                   Mount the container root filesystem read-only.
  --dry-run, -n                 Print the docker command instead of running it.
  --json                        Print the docker command as a JSON document.

Example: demmsoo run --image alpine:3.20 -- sh -c 'cat /etc/os-release'
EOF
        ;;
    remove)
        cat <<'EOF'
Usage: demmsoo remove TOOL [TOOL...] [--dry-run]
       demmsoo remove --all [--dry-run]

Remove the commands, images and cache of one or more tools. Resources
still used by other installed tools are kept, and project files
(.demmsoo.ini, .demmsoo.sh, .demmsoo.lock) are never touched. Useful to
clean up a tool that was installed only to try it.

Options:
  --all          Remove every registered tool.
  --dry-run, -n  Only show what would be removed.
  --json         Print the plan as a JSON document (implies --dry-run).

Example: demmsoo remove php --dry-run
EOF
        ;;
    config)
        cat <<'EOF'
Usage: demmsoo config [--json] [COMMAND]

Show where the configuration is loaded from and how a command is
resolved: the global config, the project manifest (.demmsoo.ini), the
project config (.demmsoo.sh), the lockfile (.demmsoo.lock) and the trust
state.

Options:
  --json   Print a stable JSON document instead of the text output.
EOF
        ;;
    allow)
        cat <<'EOF'
Usage: demmsoo allow [--yes|-y] [--json] [DIR]

Approve the project config (.demmsoo.sh) of a directory (default: the
current project). The approval is bound to the content of the file: any
later edit requires a new approval.

Options:
  --yes, -y  Approve without asking for confirmation. Required when stdin
             is not a terminal (scripts, CI, AI agents).
  --json     Print a JSON document (demmsoo.allow.v1). It does not imply
             --yes: the approval still needs --yes or a terminal.

Without --yes, demmsoo allow asks for confirmation on the terminal and
fails if stdin is not a terminal.
EOF
        ;;
    deny)
        cat <<'EOF'
Usage: demmsoo deny [--json] [DIR]

Revoke the approval for a project directory. The project config
(.demmsoo.sh) is ignored again; the manifest and the lockfile are data and
keep applying.

Options:
  --json  Print a JSON document (demmsoo.deny.v1).
EOF
        ;;
    lock)
        cat <<'EOF'
Usage: demmsoo lock [--check] [--json] [TOOL...]

Write a .demmsoo.lock file that pins the image of each tool (using the
local image ID when available). The lockfile wins over the image settings
of .demmsoo.ini and .demmsoo.sh.

Options:
  --check  Do not write: exit 1 when the lockfile is missing or differs.
  --json   Print a JSON document (demmsoo.lock.v1).
EOF
        ;;
    doctor)
        cat <<'EOF'
Usage: demmsoo doctor [--json]

Check the environment: Bash version, Docker and its daemon, ~/.local/bin
in PATH, the installed dispatcher and registry, the cache directory and
the trust state of the project config. Exits non-zero when a check fails.

Options:
  --json   Print a stable JSON document instead of the text report.
EOF
        ;;
    skill)
        cat <<'EOF'
Usage: demmsoo skill install [--user] [--dir PATH]
       demmsoo skill status [--user] [--dir PATH] [--json]
       demmsoo skill remove [--user] [--dir PATH]

Install, check or remove the Demmsoo agent skill (SKILL.md) for an AI
agent. The skill is embedded in the installed demmsoo, so no network is
needed.

Actions:
  install  Copy the skill to the target directory.
  status   Report whether the skill is installed and up to date.
  remove   Delete the installed skill (refuses if it was modified).

Options:
  --user      Use ~/.agents/skills instead of the project directory.
  --dir PATH  Use PATH as the skills directory (the skill goes in
              PATH/demmsoo/SKILL.md).
  --json      With status: print a stable JSON document.

Default target: .agents/skills/demmsoo/SKILL.md in the current directory.
EOF
        ;;
    completion)
        cat <<'EOF'
Usage: demmsoo completion bash|zsh

Print a shell completion script for demmsoo.

Example: demmsoo completion bash > ~/.local/share/bash-completion/completions/demmsoo
EOF
        ;;
    esac
    printf '\nRun "demmsoo --help" for the list of subcommands.\n'
    exit 0
}

handle_demmsoo_doctor() {
    local json=false argument
    local -a names=() statuses=() details=()
    local bash_version="${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"
    local docker_path='' cache_root cache_parent
    local failed=false docker_failed=false index first=true

    for argument in "$@"; do
        case "$argument" in
        --json) json=true ;;
        -h | --help) subcommand_usage doctor ;;
        *) usage_error "unknown demmsoo doctor option: $argument" ;;
        esac
    done

    if ((BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 3))); then
        names+=('bash')
        statuses+=('ok')
        details+=("$bash_version")
    else
        names+=('bash')
        statuses+=('fail')
        details+=("$bash_version (4.3 or newer required)")
        failed=true
    fi

    if command -v sha256sum >/dev/null 2>&1; then
        names+=('sha256')
        statuses+=('ok')
        details+=('sha256sum')
    elif command -v shasum >/dev/null 2>&1; then
        names+=('sha256')
        statuses+=('ok')
        details+=('shasum -a 256')
    else
        names+=('sha256')
        statuses+=('fail')
        details+=('sha256sum or shasum not found in PATH')
        failed=true
    fi

    if command -v docker >/dev/null 2>&1; then
        docker_path="$(command -v docker)"
        names+=('docker')
        statuses+=('ok')
        details+=("$docker_path")
        if docker info >/dev/null 2>&1; then
            names+=('docker-daemon')
            statuses+=('ok')
            details+=('daemon reachable')
        else
            names+=('docker-daemon')
            statuses+=('fail')
            details+=('daemon not reachable (is Docker running?)')
            failed=true
            docker_failed=true
        fi
    else
        names+=('docker')
        statuses+=('fail')
        details+=('docker not found in PATH')
        names+=('docker-daemon')
        statuses+=('fail')
        details+=('docker not found')
        failed=true
        docker_failed=true
    fi

    if [[ ":$PATH:" == *":$HOME/.local/bin:"* ]]; then
        names+=('path')
        statuses+=('ok')
        details+=("$HOME/.local/bin is in PATH")
    else
        names+=('path')
        statuses+=('fail')
        details+=("$HOME/.local/bin is not in PATH")
        failed=true
    fi

    if [[ -x $HOME/.local/bin/.demmsoo-dispatcher ]]; then
        names+=('dispatcher')
        statuses+=('ok')
        details+=("$HOME/.local/bin/.demmsoo-dispatcher")
    else
        names+=('dispatcher')
        statuses+=('fail')
        details+=('dispatcher not installed in ~/.local/bin')
        failed=true
    fi

    if [[ -f $registry_path ]]; then
        names+=('registry')
        statuses+=('ok')
        details+=("$registry_path")
    else
        names+=('registry')
        statuses+=('fail')
        details+=('tool registry not found')
        failed=true
    fi

    cache_root="${XDG_CACHE_HOME:-$HOME/.cache}/demmsoo"
    cache_parent="$(dirname "$cache_root")"
    if [[ -d $cache_root ]]; then
        if [[ -w $cache_root ]]; then
            names+=('cache')
            statuses+=('ok')
            details+=("$cache_root is writable")
        else
            names+=('cache')
            statuses+=('fail')
            details+=("$cache_root is not writable")
            failed=true
        fi
    elif [[ -w $cache_parent ]]; then
        names+=('cache')
        statuses+=('ok')
        details+=("$cache_root will be created")
    else
        names+=('cache')
        statuses+=('fail')
        details+=("$cache_parent is not writable")
        failed=true
    fi

    if [[ -n $PROJECT_CONFIG ]]; then
        if [[ $PROJECT_TRUSTED == true ]]; then
            names+=('project-config')
            statuses+=('ok')
            details+=("$PROJECT_CONFIG is trusted")
        else
            names+=('project-config')
            statuses+=('warn')
            details+=("$PROJECT_CONFIG is not trusted (run demmsoo allow)")
        fi
    else
        names+=('project-config')
        statuses+=('ok')
        details+=('no project config found')
    fi

    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.doctor.v1","ok":%s,"checks":[' "$([[ $failed == true ]] && printf false || printf true)"
        for index in "${!names[@]}"; do
            if [[ $first != true ]]; then
                printf ','
            fi
            first=false
            printf '{"name":"%s","status":"%s","detail":"%s"}' \
                "$(json_escape "${names[index]}")" "${statuses[index]}" "$(json_escape "${details[index]}")"
        done
        printf ']}\n'
    else
        for index in "${!names[@]}"; do
            printf '%-4s %-16s %s\n' "${statuses[index]}" "${names[index]}" "${details[index]}"
        done
    fi

    if [[ $docker_failed == true ]]; then
        return 4
    fi
    if [[ $failed == true ]]; then
        return 1
    fi
    return 0
}

handle_demmsoo_skill() {
    local -a arguments=("$@")
    local action='' skills_root='' user=false json=false argument index
    local source target target_dir installed current

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        case "$argument" in
        install | status | remove)
            if [[ -n $action ]]; then
                usage_error "unexpected argument: $argument"
            fi
            action="$argument"
            ;;
        --user) user=true ;;
        --dir)
            ((index + 1 < ${#arguments[@]})) || usage_error '--dir requires a value.'
            skills_root="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --dir=*)
            skills_root="${argument#*=}"
            ;;
        --json) json=true ;;
        -h | --help) subcommand_usage skill ;;
        -*) usage_error "unknown demmsoo skill option: $argument" ;;
        *) usage_error "unexpected argument: $argument" ;;
        esac
    done

    if [[ -z $action ]]; then
        usage_error 'demmsoo skill requires an action: install, status or remove.'
    fi
    if [[ -n $skills_root && $user == true ]]; then
        usage_error 'use either --user or --dir, not both.'
    fi

    if [[ -n $skills_root ]]; then
        skills_root="${skills_root%/}"
    elif [[ $user == true ]]; then
        skills_root="$HOME/.agents/skills"
    else
        skills_root="$PWD/.agents/skills"
    fi
    target_dir="$skills_root/demmsoo"
    target="$target_dir/SKILL.md"
    source="$SELF_PATH/.demmsoo-skill.md"

    if [[ ! -f $source ]]; then
        error "embedded skill not found: $source. Run build.sh to install or repair the environment."
    fi

    case "$action" in
    install)
        mkdir -p "$target_dir"
        if [[ -f $target ]] && cmp -s "$source" "$target"; then
            info "skill already up to date: $target"
            return 0
        fi
        cp "$source" "$target"
        info "skill installed: $target"
        ;;
    status)
        installed=false
        current=false
        if [[ -f $target ]]; then
            installed=true
            if cmp -s "$source" "$target"; then
                current=true
            fi
        fi
        if [[ $json == true ]]; then
            printf '{"schema":"demmsoo.skill.v1","path":"%s","installed":%s,"current":%s}\n' \
                "$(json_escape "$target")" "$installed" "$current"
        elif [[ $installed != true ]]; then
            info "skill not installed: $target"
        elif [[ $current == true ]]; then
            info "skill installed and up to date: $target"
        else
            info "skill installed but outdated: $target"
        fi
        if [[ $installed == true && $current == true ]]; then
            return 0
        fi
        return 1
        ;;
    remove)
        if [[ ! -f $target ]]; then
            info "skill not installed: $target"
            return 0
        fi
        if ! cmp -s "$source" "$target"; then
            error "refusing to remove a modified skill: $target"
        fi
        rm -f "$target"
        rmdir "$target_dir" 2>/dev/null || true
        info "skill removed: $target"
        ;;
    esac
}

handle_demmsoo_completion() {
    local shell_name='' argument

    for argument in "$@"; do
        case "$argument" in
        -h | --help) subcommand_usage completion ;;
        -*) usage_error "unknown demmsoo completion option: $argument" ;;
        *)
            if [[ -n $shell_name ]]; then
                usage_error "unexpected argument: $argument"
            fi
            shell_name="$argument"
            ;;
        esac
    done

    case "$shell_name" in
    bash)
        cat <<'EOF'
# bash completion for demmsoo
_demmsoo_complete() {
    local cur="${COMP_WORDS[COMP_CWORD]}"
    local subcommands="add allow completion config deny doctor help list lock remove run search skill"
    if ((COMP_CWORD == 1)); then
        COMPREPLY=($(compgen -W "$subcommands --version --help --quiet" -- "$cur"))
        return 0
    fi
    case "${COMP_WORDS[1]}" in
    add | remove | lock)
        COMPREPLY=($(compgen -W "$(demmsoo list --all --json 2>/dev/null | grep -o '"name":"[^"]*"' | cut -d'"' -f4)" -- "$cur"))
        ;;
    help)
        COMPREPLY=($(compgen -W "$subcommands" -- "$cur"))
        ;;
    completion)
        COMPREPLY=($(compgen -W "bash zsh" -- "$cur"))
        ;;
    esac
}
complete -F _demmsoo_complete demmsoo
EOF
        ;;
    zsh)
        cat <<'EOF'
#compdef demmsoo
_demmsoo() {
    local -a subcommands
    subcommands=(
        'add:Install the commands of one or more tools as permanent shims'
        'allow:Approve the project config (.demmsoo.sh) of a directory'
        'completion:Print a shell completion script'
        'config:Show where the configuration is loaded from'
        'deny:Revoke the approval for a project directory'
        'doctor:Check the environment and report problems'
        'help:Show this help, or the help of one subcommand'
        'list:Show the installed tools'
        'lock:Write a .demmsoo.lock file pinning the image of each tool'
        'remove:Remove the commands, images and cache of tools'
        'run:Run a one-off command in an arbitrary image'
        'search:Search Docker Hub for images'
        'skill:Install, check or remove the Demmsoo agent skill'
    )
    _arguments '1: :->subcommand' '*:: :->args'
    case $state in
    subcommand) _describe 'subcommand' subcommands ;;
    args)
        case $words[1] in
        completion) _values 'shell' bash zsh ;;
        help) _describe 'subcommand' subcommands ;;
        esac
        ;;
    esac
}
_demmsoo "$@"
EOF
        ;;
    '')
        usage_error 'demmsoo completion requires a shell: bash or zsh.'
        ;;
    *)
        usage_error "unsupported shell: $shell_name. Supported: bash, zsh."
        ;;
    esac
}

handle_demmsoo_config() {
    local requested='' json=false argument
    local global_present=false manifest_path='' project_path='' project_trusted=false lockfile_path=''
    local resolved_image='' derived_image='' resolved_command='' has_command=false
    local -a custom_run=()

    for argument in "$@"; do
        case "$argument" in
        --json) json=true ;;
        -h | --help) subcommand_usage config ;;
        -*) usage_error "unknown demmsoo config option: $argument" ;;
        *)
            if [[ -n $requested ]]; then
                usage_error "unexpected argument: $argument"
            fi
            requested="$argument"
            ;;
        esac
    done

    if [[ -f $DEMMSOO_GLOBAL_CONFIG ]]; then
        global_present=true
    fi
    manifest_path="$PROJECT_MANIFEST"
    project_path="$PROJECT_CONFIG"
    if [[ $PROJECT_TRUSTED == true ]]; then
        project_trusted=true
    fi
    lockfile_path="$PROJECT_LOCKFILE"

    if [[ -n $requested ]]; then
        resolve_tool_name "$requested" config
        resolved_image="$TOOL_IMAGE"
        if [[ ${#TOOL_RUN[@]} -gt 0 ]]; then
            derived_image="$(derived_image_name "$TOOL_NAME" "$TOOL_IMAGE" "${TOOL_RUN[@]}")"
            custom_run=("${TOOL_RUN[@]}")
        fi
        if [[ -n $TOOL_CONTAINER_COMMAND ]]; then
            resolved_command="$TOOL_CONTAINER_COMMAND"
            has_command=true
        fi
    fi

    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.config.v1","global_config":{"path":"%s","present":%s},"manifest":{"path":%s,"searched_from":"%s"},"project_config":{"path":%s,"trusted":%s,"searched_from":"%s"},"lockfile":{"path":%s},"command":' \
            "$(json_escape "$DEMMSOO_GLOBAL_CONFIG")" "$global_present" \
            "$(json_string_or_null "$manifest_path")" "$(json_escape "$PWD")" \
            "$(json_string_or_null "$project_path")" "$project_trusted" "$(json_escape "$PWD")" \
            "$(json_string_or_null "$lockfile_path")"
        if [[ -n $requested ]]; then
            printf '{"name":"%s","resolved_image":"%s","derived_image":%s,"custom_run":[' \
                "$(json_escape "$requested")" "$(json_escape "$resolved_image")" "$(json_string_or_null "$derived_image")"
            local index
            for ((index = 0; index < ${#custom_run[@]}; index++)); do
                if ((index > 0)); then
                    printf ','
                fi
                printf '"%s"' "$(json_escape "${custom_run[index]}")"
            done
            printf '],"resolved_command":%s}' "$(json_string_or_null "$resolved_command")"
        else
            printf 'null'
        fi
        printf '}\n'
        return 0
    fi

    printf 'global config:    %s' "$DEMMSOO_GLOBAL_CONFIG"
    if [[ $global_present == true ]]; then
        printf ' (present)\n'
    else
        printf ' (not present)\n'
    fi

    if [[ -n $manifest_path ]]; then
        printf 'manifest:         %s\n' "$manifest_path"
    else
        printf 'manifest:         none (searched from %s upward)\n' "$PWD"
    fi

    if [[ -z $project_path ]]; then
        printf 'project config:   none (searched from %s upward)\n' "$PWD"
    else
        printf 'project config:   %s' "$project_path"
        if [[ $project_trusted == true ]]; then
            printf ' (trusted)\n'
        else
            printf ' (not trusted; run "demmsoo allow")\n'
        fi
    fi

    if [[ -n $lockfile_path ]]; then
        printf 'lockfile:         %s\n' "$lockfile_path"
    else
        printf 'lockfile:         none\n'
    fi

    if [[ -n $requested ]]; then
        printf 'resolved image:   %s\n' "$resolved_image"
        if [[ ${#custom_run[@]} -gt 0 ]]; then
            local run_line
            printf 'derived image:    %s\n' "$derived_image"
            for run_line in "${custom_run[@]}"; do
                printf 'custom run:       %s\n' "$run_line"
            done
        fi
        if [[ $has_command == true ]]; then
            printf 'resolved command: %s\n' "$resolved_command"
        else
            printf 'resolved command: (verbatim command args)\n'
        fi
    fi
}

handle_demmsoo_allow() {
    local dir='' candidate assume_yes=false json=false argument digest

    for argument in "$@"; do
        case "$argument" in
        -h | --help)
            subcommand_usage allow
            ;;
        --yes | -y)
            assume_yes=true
            ;;
        --json)
            json=true
            ;;
        -*)
            usage_error "unknown demmsoo allow option: $argument"
            ;;
        *)
            if [[ -n $dir ]]; then
                usage_error "unexpected argument: $argument"
            fi
            dir="$argument"
            ;;
        esac
    done

    if [[ -z $dir ]]; then
        if [[ -n $PROJECT_CONFIG ]]; then
            dir="$(dirname "$PROJECT_CONFIG")"
        else
            error 'no project config found from the current directory; run demmsoo allow inside the project or pass a directory.'
        fi
    fi
    if [[ ! -d $dir ]]; then
        usage_error "not a directory: $dir"
    fi
    candidate="$dir/.demmsoo.sh"
    if [[ ! -f $candidate ]]; then
        error "no project config found in: $dir"
    fi

    # Computed once: the prompt shows it and the JSON document reports it.
    # A missing sha256sum/shasum fails here instead of silently recording no
    # trust record.
    digest="$(demmsoo_digest "$candidate")"

    if [[ $assume_yes != true ]]; then
        if [[ ! -t 0 ]]; then
            approval_error 'demmsoo allow requires a terminal for confirmation; pass --yes to approve non-interactively.'
        fi
        printf 'Allow demmsoo config %s (digest %s)? [y/N] ' "$candidate" "${digest:0:12}"
        local reply=''
        read -r reply || reply=''
        if [[ $reply != y && $reply != Y ]]; then
            approval_error 'not confirmed; the config remains untrusted.'
        fi
    fi

    demmsoo_trust_record "$dir" "$candidate"
    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.allow.v1","dir":"%s","config":"%s","digest":"%s","trusted":true}\n' \
            "$(json_escape "$dir")" "$(json_escape "$candidate")" "$(json_escape "$digest")"
    else
        info "config trusted for $dir"
    fi
}

handle_demmsoo_deny() {
    local dir='' store json=false argument removed=false

    for argument in "$@"; do
        case "$argument" in
        -h | --help)
            subcommand_usage deny
            ;;
        --json)
            json=true
            ;;
        -*)
            usage_error "unknown demmsoo deny option: $argument"
            ;;
        *)
            if [[ -n $dir ]]; then
                usage_error "unexpected argument: $argument"
            fi
            dir="$argument"
            ;;
        esac
    done

    if [[ -z $dir ]]; then
        if [[ -n $PROJECT_CONFIG ]]; then
            dir="$(dirname "$PROJECT_CONFIG")"
        else
            dir="$PWD"
        fi
    fi
    store="$(demmsoo_trust_store_file "$dir")"
    if [[ -f $store ]]; then
        rm -f "$store"
        removed=true
    fi
    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.deny.v1","dir":"%s","trusted":false,"removed":%s}\n' \
            "$(json_escape "$dir")" "$removed"
    elif [[ $removed == true ]]; then
        info "trust removed for $dir"
    else
        info "no trust record for $dir"
    fi
}

handle_demmsoo_lock() {
    local -a arguments=("$@")
    local -a requested=()
    local -a tools=()
    local -a available=()
    local tool_name tool_command image_id lock_path lock_dir
    local argument check=false json=false changed=false temporary_file index

    for argument in "${arguments[@]}"; do
        case "$argument" in
        --check) check=true ;;
        --json) json=true ;;
        -h | --help) subcommand_usage lock ;;
        -*) usage_error "unknown demmsoo lock option: $argument" ;;
        *) requested+=("$argument") ;;
        esac
    done

    for tool_name in $(demmsoo_all_tools); do
        available+=("$tool_name")
        if [[ ${#requested[@]} -eq 0 ]]; then
            tools+=("$tool_name")
        elif [[ " ${requested[*]} " == *" $tool_name "* ]]; then
            tools+=("$tool_name")
        fi
    done

    for tool_name in "${requested[@]}"; do
        if ! declare -F "demmsoo_tool_${tool_name}" >/dev/null; then
            usage_error "unknown tool: $tool_name. Available tools: ${available[*]}."
        fi
    done

    if [[ ${#tools[@]} -eq 0 ]]; then
        usage_error 'demmsoo lock: no matching tools.'
    fi

    if [[ -n $PROJECT_CONFIG ]]; then
        lock_dir="$(dirname "$PROJECT_CONFIG")"
    else
        lock_dir="$PWD"
    fi
    lock_path="$lock_dir/.demmsoo.lock"

    temporary_file="$(mktemp "${lock_path}.XXXXXX")"
    {
        printf '# demmsoo lockfile. Generated by "demmsoo lock"; do not edit by hand.\n'
        printf '# Pins the image per command. The lockfile wins over .demmsoo.ini and .demmsoo.sh.\n\n'
        for tool_name in "${tools[@]}"; do
            "demmsoo_tool_${tool_name}"
            for tool_command in "${TOOL_COMMANDS[@]}"; do
                if declare -F "demmsoo_override_${tool_command}" >/dev/null; then
                    "demmsoo_override_${tool_command}"
                fi
                image_id="$TOOL_IMAGE"
                if docker image inspect "$TOOL_IMAGE" >/dev/null 2>&1; then
                    image_id="$(docker image inspect --format '{{.Id}}' "$TOOL_IMAGE")"
                fi
                printf '[%s]\n' "$tool_command"
                printf 'image = %s\n' "$image_id"
                printf '\n'
            done
        done
    } >"$temporary_file"

    if [[ $check == true ]]; then
        if [[ -f $lock_path ]] && cmp -s "$temporary_file" "$lock_path"; then
            changed=false
        else
            changed=true
        fi
        rm -f "$temporary_file"
        if [[ $json == true ]]; then
            printf '{"schema":"demmsoo.lock.v1","path":"%s","tools":[' "$(json_escape "$lock_path")"
            for ((index = 0; index < ${#tools[@]}; index++)); do
                if ((index > 0)); then
                    printf ','
                fi
                printf '"%s"' "$(json_escape "${tools[index]}")"
            done
            printf '],"up_to_date":%s}\n' "$([[ $changed == true ]] && printf false || printf true)"
        elif [[ $changed == true ]]; then
            printf 'demmsoo: lockfile is out of date: %s\n' "$lock_path" >&2
        else
            info "lockfile is up to date: $lock_path"
        fi
        if [[ $changed == true ]]; then
            exit 1
        fi
        exit 0
    fi

    mv -f "$temporary_file" "$lock_path"

    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.lock.v1","path":"%s","tools":[' "$(json_escape "$lock_path")"
        for ((index = 0; index < ${#tools[@]}; index++)); do
            if ((index > 0)); then
                printf ','
            fi
            printf '"%s"' "$(json_escape "${tools[index]}")"
        done
        printf '],"up_to_date":true}\n'
    else
        info "lockfile written: $lock_path"
    fi
}

load_demmsoo_config

usage() {
    cat <<'EOF'
Demmsoo runs developer tools inside Docker containers, without installing
them on your machine. Tool commands (php, node, composer, ...) accept the
same arguments as the original executables.

Usage:
  demmsoo SUBCOMMAND [ARGUMENTS...]
  TOOL [WRAPPER_OPTIONS...] [--] [COMMAND_ARGUMENTS...]

No tool is preinstalled: install the ones you need with "demmsoo add",
and find more with "demmsoo search" and "demmsoo list".

Subcommands:
  add      Install the commands of one or more tools as permanent shims.
  list     Show the installed tools (--all: every registered tool).
  search   Search Docker Hub for images.
  run      Run a one-off command in an arbitrary image.
  remove   Remove the commands, images and cache of tools.
  config   Show where the configuration is loaded from.
  allow    Approve the project config (.demmsoo.sh) of a directory.
  deny     Revoke the approval for a project directory.
  lock     Write a .demmsoo.lock file pinning the image of each tool.
  doctor   Check the environment and report problems.
  skill    Install, check or remove the Demmsoo agent skill.
  completion  Print a shell completion script (bash or zsh).
  help     Show this help, or the help of one subcommand.

Options:
  --version  Show the demmsoo version.
  --quiet    Suppress informational messages (errors and warnings stay).

Wrapper options (accepted only immediately after the tool command name;
as soon as a command argument is found, the rest is passed untouched):
  --demmsoo-root, --ler          Run the command as root in the container
  --demmsoo-port PORT            Publish the same host and container port
  --demmsoo-port HOST:CONTAINER  Publish different host and container ports
  --demmsoo-help, --leh          Show this help

Run "demmsoo SUBCOMMAND --help" for the details of a subcommand.
EOF
}

case "$SELF_NAME" in
.demmsoo-dispatcher)
    [[ $# -gt 0 ]] || error 'internal dispatcher requires a shim command.'
    command_name="$1"
    shift
    ;;
*)
    command_name="$SELF_NAME"
    ;;
esac

command_args=()
wrapper_options=()
publish_requested=false
PUBLISHED_HOST_PORT=''
server_active=false

while (($# > 0)); do
    if [[ $1 == '--' ]]; then
        shift
        command_args+=("$@")
        break
    fi

    case "$1" in
    --demmsoo-root | --ler)
        wrapper_options+=(--demmsoo-root)
        ;;
    --demmsoo-port | --lep)
        [[ $# -ge 2 ]] || usage_error '--demmsoo-port requires a value.'
        wrapper_options+=(--demmsoo-port "$2")
        publish_requested=true
        shift
        ;;
    --demmsoo-port=* | --lep=*)
        wrapper_options+=(--demmsoo-port "${1#*=}")
        publish_requested=true
        ;;
    --demmsoo-help | --leh)
        usage
        exit 0
        ;;
    *)
        command_args+=("$@")
        break
        ;;
    esac

    shift
done

resolve_tool_name() {
    local name="$1" context="${2:-shim}" tool_function matched=false

    TOOL_NAME=''
    TOOL_IMAGE=''
    TOOL_COMMANDS=()
    TOOL_CONTAINER_COMMAND=''
    TOOL_ENTRYPOINT=''
    TOOL_USER='host'
    TOOL_ENV=()
    TOOL_MOUNTS=()
    TOOL_CACHE_NAME=''
    TOOL_CACHE_MOUNT=''
    TOOL_CACHE_ENV=()
    TOOL_SERVER_TRIGGER=''
    TOOL_SERVER_ENGINE=''
    TOOL_SERVER_ADAPTERS=()
    TOOL_HOOKS=()
    TOOL_RUN=()

    for tool_function in $(demmsoo_all_tools); do
        "demmsoo_tool_${tool_function}"
        if [[ " ${TOOL_COMMANDS[*]} " == *" $name "* ]]; then
            matched=true
            break
        fi
    done

    if [[ $matched != true ]]; then
        if [[ $context == config ]]; then
            local -a available=()
            for tool_function in $(demmsoo_all_tools); do
                available+=("$tool_function")
            done
            usage_error "unknown tool: $name. Available tools: ${available[*]}."
        fi
        usage_error "unsupported shim command: $name"
    fi

    local index

    # Manifest section for this command (data, lower priority than code).
    if [[ -n $PROJECT_MANIFEST ]]; then
        for ((index = 0; index < ${#MANIFEST_SECTIONS[@]}; index++)); do
            if [[ ${MANIFEST_SECTIONS[index]} == "$name" ]]; then
                demmsoo_apply_ini_section "$name" "$((index + 1))" 'MANIFEST'
            fi
        done
    fi

    if declare -F "demmsoo_override_${name}" >/dev/null; then
        "demmsoo_override_${name}"
    fi

    # Lockfile section for this command (data, highest priority, image only).
    if [[ -n $PROJECT_LOCKFILE ]]; then
        for ((index = 0; index < ${#INI_SECTIONS[@]}; index++)); do
            if [[ ${INI_SECTIONS[index]} == "$name" ]]; then
                demmsoo_apply_ini_section "$name" "$((index + 1))"
            fi
        done
    fi
}

resolve_tool() {
    resolve_tool_name "$command_name"

    image="$TOOL_IMAGE"
    # Empty TOOL_CONTAINER_COMMAND means pass-through: command_args become the
    # container command verbatim (used by demmsoo run and by images that rely
    # on their own ENTRYPOINT). Use ${var-default}, not ${var:-default}.
    container_command="${TOOL_CONTAINER_COMMAND-$command_name}"
    cache_name="$TOOL_CACHE_NAME"
    tool_user="$TOOL_USER"
    tool_entrypoint="$TOOL_ENTRYPOINT"
    tool_env=("${TOOL_ENV[@]}")
    tool_mounts=("${TOOL_MOUNTS[@]}")
    tool_cache_mount="$TOOL_CACHE_MOUNT"
    tool_cache_env=("${TOOL_CACHE_ENV[@]}")
    tool_server_trigger="$TOOL_SERVER_TRIGGER"
    tool_server_engine="$TOOL_SERVER_ENGINE"
    tool_server_adapters=("${TOOL_SERVER_ADAPTERS[@]}")
    tool_hooks=("${TOOL_HOOKS[@]}")
    tool_run=("${TOOL_RUN[@]}")
}

demmsoo_shim_template() {
    cat <<'SHIM'
#!/usr/bin/env bash

set -Eeuo pipefail

command_name="${0##*/}"
dispatcher="${HOME:?HOME is not set}/.local/bin/.demmsoo-dispatcher"

if [[ ! -x "$dispatcher" ]]; then
    printf 'demmsoo: dispatcher not found: %s\n' "$dispatcher" >&2
    printf 'Run build.sh to install or repair the environment.\n' >&2
    exit 1
fi

exec "$dispatcher" "$command_name" "$@"
SHIM
}

# True when at least one command of the tool is installed as a demmsoo shim
# in ~/.local/bin. A file that is not a demmsoo shim does not count.
tool_is_installed() {
    local tool_command destination
    for tool_command in "${TOOL_COMMANDS[@]}"; do
        destination="$HOME/.local/bin/$tool_command"
        if [[ -f $destination ]] && grep -Fq '.demmsoo-dispatcher' "$destination" 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

handle_demmsoo_list() {
    local tool_name marker show_all=false json=false argument
    local installed project custom first=true command first_command
    local -a names=() images=() commands_text=() markers=()
    local name_width=0 image_width=0 index

    for argument in "$@"; do
        case "$argument" in
        --all) show_all=true ;;
        --json) json=true ;;
        -h | --help) subcommand_usage list ;;
        *) usage_error "unknown demmsoo list option: $argument" ;;
        esac
    done

    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.list.v1","tools":['
    fi

    for tool_name in $(demmsoo_all_tools); do
        TOOL_RUN=()
        marker=''
        project=false
        custom=false
        if [[ " ${DEMMSOO_EXTRA_TOOLS[*]} " == *" $tool_name "* ]]; then
            marker=' (project)'
            project=true
        fi
        "demmsoo_tool_${tool_name}"
        if [[ ${#TOOL_RUN[@]} -gt 0 ]]; then
            marker="$marker (custom)"
            custom=true
        fi
        installed=false
        if tool_is_installed; then
            installed=true
        fi
        if [[ $show_all != true && $installed != true ]]; then
            continue
        fi
        if [[ $json == true ]]; then
            if [[ $first != true ]]; then
                printf ','
            fi
            first=false
            printf '{"name":"%s","image":"%s","commands":[' "$(json_escape "$TOOL_NAME")" "$(json_escape "$TOOL_IMAGE")"
            first_command=true
            for command in "${TOOL_COMMANDS[@]}"; do
                if [[ $first_command != true ]]; then
                    printf ','
                fi
                first_command=false
                printf '"%s"' "$(json_escape "$command")"
            done
            printf '],"installed":%s,"project":%s,"custom":%s}' "$installed" "$project" "$custom"
        else
            names+=("$TOOL_NAME")
            images+=("$TOOL_IMAGE")
            commands_text+=("commands: ${TOOL_COMMANDS[*]}")
            markers+=("$marker")
            if ((${#TOOL_NAME} > name_width)); then
                name_width=${#TOOL_NAME}
            fi
            if ((${#TOOL_IMAGE} > image_width)); then
                image_width=${#TOOL_IMAGE}
            fi
        fi
    done

    if [[ $json == true ]]; then
        printf ']}\n'
        return 0
    fi

    if [[ ${#names[@]} -eq 0 ]]; then
        if [[ $DEMMSOO_QUIET != true ]]; then
            printf 'demmsoo: no tools installed. Install one with "demmsoo add TOOL".\n' >&2
        fi
        return 0
    fi

    for ((index = 0; index < ${#names[@]}; index++)); do
        printf '%-*s %-*s %s%s\n' \
            "$name_width" "${names[index]}" \
            "$image_width" "${images[index]}" \
            "${commands_text[index]}" "${markers[index]}"
    done
}

# Name of the derived image for a tool that declares TOOL_RUN instructions.
# The tag is a digest of the base image and the instructions, so the image is
# rebuilt automatically only when the definition changes.
derived_image_name() {
    local tool_name="$1" base="$2" line
    local hash_input="$base" hash
    shift 2
    for line in "$@"; do
        hash_input+=$'\n'"$line"
    done
    hash="$(printf '%s' "$hash_input" | demmsoo_sha256 | cut -c1-12)"
    printf 'demmsoo/%s:%s' "$tool_name" "$hash"
}

# If the tool (or a config override) declares TOOL_RUN instructions, build a
# derived image from the base image on demand and use it. The generated
# Dockerfile is minimal: FROM <base> plus one RUN per instruction.
ensure_tool_image() {
    [[ ${#tool_run[@]} -gt 0 ]] || return 0
    require_docker

    local derived run_line temporary_context
    derived="$(derived_image_name "$TOOL_NAME" "$image" "${tool_run[@]}")"

    if ! docker image inspect "$derived" >/dev/null 2>&1; then
        printf 'demmsoo: building custom image %s (base: %s)...\n' "$derived" "$image" >&2
        temporary_context="$(mktemp -d)"
        {
            printf 'FROM %s\n' "$image"
            for run_line in "${tool_run[@]}"; do
                printf 'RUN %s\n' "$run_line"
            done
        } >"$temporary_context/Dockerfile"
        if ! docker build -t "$derived" "$temporary_context" >&2; then
            rm -rf "$temporary_context"
            error "failed to build the custom image $derived."
        fi
        rm -rf "$temporary_context"
    fi

    image="$derived"
}

# Print a character repeated COUNT times.
repeat_char() {
    local char="$1" count="$2" out=''
    while ((count-- > 0)); do
        out+="$char"
    done
    printf '%s' "$out"
}

# Print a horizontal rule of the search table. Arguments: left corner,
# middle junction, right corner, then one width per column.
table_rule() {
    local left="$1" middle="$2" right="$3" line index
    shift 3
    local -a widths=("$@")
    line="$left"
    for index in "${!widths[@]}"; do
        if ((index > 0)); then
            line+="$middle"
        fi
        line+="$(repeat_char '─' $((widths[index] + 2)))"
    done
    printf '%s%s\n' "$line" "$right"
}

# Print the display width of a string in terminal columns. ASCII text is
# measured by length; anything else goes through `wc -L`, which accounts for
# wide characters (emoji, CJK) that occupy two columns. Where `wc -L` is not
# available (BSD/macOS), the character count is used as a fallback.
display_width() {
    local value="$1" width
    if [[ $value != *[![:ascii:]]* ]]; then
        printf '%s' "${#value}"
        return 0
    fi
    width="$(printf '%s' "$value" | wc -L 2>/dev/null)" || width=''
    width="${width//[[:space:]]/}"
    if [[ ! $width =~ ^[0-9]+$ ]]; then
        width="${#value}"
    fi
    printf '%s' "$width"
}

# Cut a string to a maximum display width, ending with an ellipsis when it
# does not fit. Used for cells that must not widen the table.
truncate_columns() {
    local value="$1" width="$2" out='' char
    if (($(display_width "$value") <= width)); then
        printf '%s' "$value"
        return 0
    fi
    if ((width < 2)); then
        if ((width == 1)); then
            printf '…'
        fi
        return 0
    fi
    while ((${#value} > 0)); do
        char="${value:0:1}"
        if (($(display_width "$out$char…") > width)); then
            break
        fi
        out+="$char"
        value="${value:1}"
    done
    printf '%s…' "$out"
}

# Print one table row. Arguments are width/value pairs; a negative width
# right-aligns the value. Padding uses the display width, so wide characters
# do not shift the borders; a value wider than its column is truncated.
table_row() {
    local line='│' width value padding
    while (($# > 0)); do
        width="$1"
        value="$2"
        shift 2
        if [[ $width == -* ]]; then
            padding=$((${width#-} - $(display_width "$value")))
            if ((padding < 0)); then
                padding=0
            fi
            line+=" $(repeat_char ' ' "$padding")$value │"
        else
            value="$(truncate_columns "$value" "$width")"
            padding=$((width - $(display_width "$value")))
            if ((padding < 0)); then
                padding=0
            fi
            line+=" $value$(repeat_char ' ' "$padding") │"
        fi
    done
    printf '%s\n' "$line"
}

# Wrap text to a maximum display width, breaking on spaces when possible and
# hard-splitting a single word that is longer than the width. `fold` counts
# characters, not columns, so it cannot be used with wide characters.
fold_columns() {
    local text="$1" width="$2"
    local -a words=()
    local line='' word candidate chunk char
    read -r -a words <<<"$text"
    if [[ ${#words[@]} -eq 0 ]]; then
        # An empty text still occupies one (empty) line.
        printf '\n'
        return 0
    fi
    for word in "${words[@]}"; do
        if [[ -z $line ]]; then
            candidate="$word"
        else
            candidate="$line $word"
        fi
        if (($(display_width "$candidate") <= width)); then
            line="$candidate"
            continue
        fi
        if [[ -n $line ]]; then
            printf '%s\n' "$line"
            line=''
        fi
        # Hard-split a word that does not fit on a line by itself.
        chunk=''
        while (($(display_width "$word") > width)); do
            chunk=''
            while ((${#word} > 0)); do
                char="${word:0:1}"
                if (($(display_width "$chunk$char") > width)); then
                    break
                fi
                chunk+="$char"
                word="${word:1}"
            done
            printf '%s\n' "$chunk"
        done
        line="$word"
    done
    if [[ -n $line ]]; then
        printf '%s\n' "$line"
    fi
}

# Wrap a URL to a maximum display width, preferring to break after a "/" so
# the path stays readable. A single segment wider than the column is
# hard-split.
fold_url() {
    local url="$1" width="$2"
    local -a pieces=()
    local line='' segment candidate index
    while [[ -n $url ]]; do
        segment="${url%%/*}"
        if [[ $segment != "$url" ]]; then
            segment+='/'
            url="${url#*/}"
        else
            url=''
        fi
        candidate="$line$segment"
        if (($(display_width "$candidate") <= width)); then
            line="$candidate"
            continue
        fi
        if [[ -n $line ]]; then
            printf '%s\n' "$line"
            line=''
        fi
        if (($(display_width "$segment") > width)); then
            pieces=()
            mapfile -t pieces < <(fold_columns "$segment" "$width")
            for ((index = 0; index < ${#pieces[@]} - 1; index++)); do
                printf '%s\n' "${pieces[index]}"
            done
            line="${pieces[${#pieces[@]} - 1]}"
        else
            line="$segment"
        fi
    done
    if [[ -n $line ]]; then
        printf '%s\n' "$line"
    fi
}

# Search Docker Hub and print the results sorted by official status and star
# count. Uses the `docker search` command (docker is already a requirement).
handle_demmsoo_search() {
    local term='' json=false plain=false limit='' argument
    local official stars name description url raw_name is_official
    local -a names=() raw_names=() officials=() star_counts=() descriptions=() urls=()
    local -a description_lines=() url_lines=()
    local name_width=4 stars_width=5 url_width=3 description_width
    local terminal_width max_name_width available_width table_width index line row_count
    local -a arguments=("$@")

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        case "$argument" in
        --json) json=true ;;
        --plain) plain=true ;;
        --limit)
            ((index + 1 < ${#arguments[@]})) || usage_error '--limit requires a value.'
            limit="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --limit=*)
            limit="${argument#*=}"
            ;;
        -h | --help) subcommand_usage search ;;
        -*) usage_error "unknown demmsoo search option: $argument" ;;
        *)
            if [[ -n $term ]]; then
                usage_error "unexpected argument: $argument"
            fi
            term="$argument"
            ;;
        esac
    done

    if [[ -z $term ]]; then
        usage_error 'demmsoo search requires a search term.'
    fi

    if [[ -n $limit && ! $limit =~ ^[1-9][0-9]*$ ]]; then
        usage_error "Invalid limit: $limit. Use a positive integer."
    fi

    require_docker

    # The `|` separator (not a tab) is required: IsOfficial is empty for
    # non-official images, and bash `read` strips leading IFS whitespace,
    # which would shift all the fields.
    while IFS='|' read -r official stars name description; do
        raw_name="$name"
        # Official images live at hub.docker.com/_/<name>; community
        # images at hub.docker.com/r/<namespace>/<name>. The scheme is
        # dropped from the display so the URL fits in its column.
        if [[ -n $official || $name != */* ]]; then
            url="hub.docker.com/_/${name##*/}"
            name="$name${official:+ [official]}"
            is_official=true
        else
            url="hub.docker.com/r/$name"
            is_official=false
        fi
        names+=("$name")
        raw_names+=("$raw_name")
        officials+=("$is_official")
        star_counts+=("$stars")
        descriptions+=("$description")
        urls+=("$url")
    done < <(docker search --no-trunc --limit 25 \
        --format '{{.IsOfficial}}|{{.StarCount}}|{{.Name}}|{{.Description}}' \
        "$term" | sort -t'|' -k1,1r -k2,2nr)

    if [[ -n $limit && ${#names[@]} -gt $limit ]]; then
        names=("${names[@]:0:limit}")
        raw_names=("${raw_names[@]:0:limit}")
        officials=("${officials[@]:0:limit}")
        star_counts=("${star_counts[@]:0:limit}")
        descriptions=("${descriptions[@]:0:limit}")
        urls=("${urls[@]:0:limit}")
    fi

    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.search.v1","term":"%s","results":[' "$(json_escape "$term")"
        for index in "${!names[@]}"; do
            if ((index > 0)); then
                printf ','
            fi
            printf '{"name":"%s","official":%s,"stars":%s,"description":"%s","url":"%s"}' \
                "$(json_escape "${raw_names[index]}")" "${officials[index]}" "${star_counts[index]:-0}" \
                "$(json_escape "${descriptions[index]}")" "$(json_escape "${urls[index]}")"
        done
        printf ']}\n'
        return 0
    fi

    if [[ ${#names[@]} -eq 0 ]]; then
        printf 'No results for "%s".\n' "$term"
        return 0
    fi

    if [[ $plain == true ]]; then
        for index in "${!names[@]}"; do
            printf '%s\t%s\t%s\t%s\n' \
                "${raw_names[index]}" "${star_counts[index]:-0}" \
                "${officials[index]}" "${descriptions[index]}"
        done
        return 0
    fi

    for index in "${!names[@]}"; do
        if (($(display_width "${names[index]}") > name_width)); then
            name_width=$(display_width "${names[index]}")
        fi
        if ((${#star_counts[index]} > stars_width)); then
            stars_width=${#star_counts[index]}
        fi
        if (($(display_width "${urls[index]}") > url_width)); then
            url_width=$(display_width "${urls[index]}")
        fi
    done

    # Fit the table in the terminal: the description column takes the
    # remaining space, with a floor so the table stays readable. COLUMNS is
    # usually a shell variable, not exported, so a real terminal is asked
    # directly first.
    terminal_width=''
    if [[ -t 1 ]]; then
        terminal_width="$(tput cols 2>/dev/null || true)"
    fi
    if [[ ! $terminal_width =~ ^[0-9]+$ ]]; then
        terminal_width="${COLUMNS:-}"
    fi
    if [[ ! $terminal_width =~ ^[0-9]+$ ]]; then
        terminal_width=100
    fi
    if ((terminal_width < 70)); then
        terminal_width=70
    fi

    # A very long image name would squeeze every other column: cap it at
    # half the terminal and let table_row truncate the few names that do
    # not fit.
    max_name_width=$((terminal_width / 2))
    if ((name_width > max_name_width)); then
        name_width=$max_name_width
    fi

    # Space left for the two text columns after the fixed ones and the
    # borders (5 borders + 2 padding per column = 13).
    available_width=$((terminal_width - name_width - stars_width - 13))

    # The URL column takes its natural width, capped at half the available
    # space so the description keeps room to breathe.
    if ((url_width > available_width / 2)); then
        url_width=$((available_width / 2))
    fi
    if ((url_width < 12)); then
        url_width=12
    fi

    description_width=$((available_width - url_width))
    if ((description_width < 12)); then
        # Keep the DESCRIPTION header readable by shrinking the URL column.
        description_width=12
        url_width=$((available_width - description_width))
        if ((url_width < 12)); then
            url_width=12
        fi
    fi

    # The minimum widths may still overflow a very narrow terminal: take the
    # excess from the name column, which table_row truncates.
    table_width=$((name_width + stars_width + description_width + url_width + 13))
    if ((table_width > terminal_width)); then
        name_width=$((name_width - (table_width - terminal_width)))
        if ((name_width < 8)); then
            name_width=8
        fi
    fi

    table_rule '┌' '┬' '┐' "$name_width" "$stars_width" "$description_width" "$url_width"
    table_row "$name_width" 'NAME' "-$stars_width" 'STARS' "$description_width" 'DESCRIPTION' "$url_width" 'URL'
    table_rule '├' '┼' '┤' "$name_width" "$stars_width" "$description_width" "$url_width"

    for index in "${!names[@]}"; do
        description_lines=()
        url_lines=()
        mapfile -t description_lines < <(fold_columns "${descriptions[index]}" "$description_width")
        mapfile -t url_lines < <(fold_url "${urls[index]}" "$url_width")
        row_count=${#description_lines[@]}
        if ((${#url_lines[@]} > row_count)); then
            row_count=${#url_lines[@]}
        fi
        for ((line = 0; line < row_count; line++)); do
            if ((line == 0)); then
                table_row "$name_width" "${names[index]}" "-$stars_width" "${star_counts[index]}" \
                    "$description_width" "${description_lines[line]:-}" "$url_width" "${url_lines[line]:-}"
            else
                table_row "$name_width" '' "-$stars_width" '' \
                    "$description_width" "${description_lines[line]:-}" "$url_width" "${url_lines[line]:-}"
            fi
        done
    done

    table_rule '└' '┴' '┘' "$name_width" "$stars_width" "$description_width" "$url_width"
}

# Extract the command name from an image reference of the form
# "NAME[:TAG]", "NAMESPACE/NAME[:TAG]" or "registry:port/NAME[:TAG]": the
# command is the last path segment without its tag or digest.
command_name_from_image() {
    local image="$1" candidate
    candidate="${image%%@*}"
    candidate="${candidate##*/}"
    candidate="${candidate%%:*}"
    if [[ ! $candidate =~ ^[a-z][a-z0-9_-]*$ ]]; then
        return 1
    fi
    printf '%s\n' "$candidate"
}

# Split "php:8.4-alpine" into command name and image reference: the
# command is the last path segment of the image, without its tag or digest
# ("team/helmctl:1.2.3" -> helmctl), so namespace names are accepted as
# long as they end in a valid command name.
custom_image_split() {
    local argument="$1" name tag
    if [[ $argument == *@* ]]; then
        usage_error "demmsoo add: digests are not supported in the short form: $argument. Use: demmsoo add NAME --image IMAGE."
    fi
    name="${argument%%:*}"
    tag="${argument#*:}"
    name="${name##*/}"
    if [[ $name == "$argument" ]]; then
        # No tag: creating a tool pointing at an unpinned image would be a
        # silent surprise, so the short form requires a tag.
        usage_error "demmsoo add: $name is not in the registry. Give an image with a tag: demmsoo add ${name}:IMAGE_TAG."
    fi
    if [[ ! $name =~ ^[a-z][a-z0-9_-]*$ ]]; then
        usage_error "demmsoo add: '$name' is not a valid command name (from $argument)."
    fi
    [[ $tag == *:* ]] && usage_error "demmsoo add: ambiguous image reference: $argument. Use: demmsoo add ${name} --image '$argument'."
    IMAGE_NAME="$name"
    IMAGE_REF="$argument"
}

handle_demmsoo_add() {
    local -a arguments=("$@")
    local -a requested=()
    local -a available=()
    local -a pin_names=() pin_images=()
    local -a actions=()
    local argument tool_name tool_command destination shim_content temporary_file
    local index name image_ref dry_run=false json=false

    # Pre-parse: only --image is an option; everything else is a tool name,
    # either plain (registry/project tools) or NAME:TAG (custom form).
    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        case "$argument" in
        -h | --help)
            subcommand_usage add
            ;;
        --dry-run | -n)
            dry_run=true
            ;;
        --json)
            json=true
            dry_run=true
            ;;
        --image)
            ((index > 0 && index + 1 < ${#arguments[@]})) || usage_error 'use demmsoo add NAME --image IMAGE (the name must come first).'
            name="${arguments[index - 1]}"
            [[ $name != -* ]] || usage_error 'use demmsoo add NAME --image IMAGE (the name must come first).'
            # The name may already have been queued as a plain tool when it
            # is a registry tool (demmsoo add php --image ...): move it out
            # of the plain list, otherwise it would be processed twice.
            if [[ ${requested[${#requested[@]} - 1]:-} == "$name" ]]; then
                unset 'requested[${#requested[@]} - 1]'
            fi
            pin_names+=("$name")
            pin_images+=("${arguments[index + 1]}")
            index=$((index + 1))
            ;;
        --image=*)
            ((index > 0)) || usage_error 'use demmsoo add NAME --image=IMAGE (the name must come first).'
            name="${arguments[index - 1]}"
            [[ $name != -* ]] || usage_error 'use demmsoo add NAME --image=IMAGE (the name must come first).'
            if [[ ${requested[${#requested[@]} - 1]:-} == "$name" ]]; then
                unset 'requested[${#requested[@]} - 1]'
            fi
            pin_names+=("$name")
            pin_images+=("${argument#*=}")
            ;;
        -*)
            usage_error "unknown demmsoo add option: $argument"
            ;;
        *)
            if [[ $argument == *:* ]]; then
                custom_image_split "$argument"
                pin_names+=("$IMAGE_NAME")
                pin_images+=("$IMAGE_REF")
            else
                requested+=("$argument")
            fi
            ;;
        esac
    done

    if [[ ${#requested[@]} -eq 0 && ${#pin_names[@]} -eq 0 ]]; then
        usage_error 'demmsoo add requires at least one tool name.'
    fi

    for tool_name in $(demmsoo_all_tools); do
        available+=("$tool_name")
    done

    # Plain names must exist as registry or project tools.
    for tool_name in "${requested[@]}"; do
        if ! declare -F "demmsoo_tool_${tool_name}" >/dev/null; then
            usage_error "unknown tool: $tool_name. Available tools: ${available[*]}. For a tool that is not registered use: demmsoo add ${tool_name}:IMAGE_TAG."
        fi
    done

    # Explicit images (NAME:IMAGE or NAME --image IMAGE):
    # - name already defined (registry, project or custom): pin the image;
    # - name unknown: define a new custom tool with one command.
    local was_defined
    for ((index = 0; index < ${#pin_names[@]}; index++)); do
        name="${pin_names[index]}"
        image_ref="${pin_images[index]}"
        [[ $image_ref =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]*$ ]] || usage_error "invalid image '$image_ref'."
    done

    if [[ $dry_run == true ]]; then
        for ((index = 0; index < ${#pin_names[@]}; index++)); do
            name="${pin_names[index]}"
            image_ref="${pin_images[index]}"
            if declare -F "demmsoo_tool_${name}" >/dev/null; then
                actions+=("pin:$name:$image_ref")
            else
                actions+=("define:$name:$image_ref")
            fi
        done
        for tool_name in "${requested[@]}"; do
            "demmsoo_tool_${tool_name}"
            for tool_command in "${TOOL_COMMANDS[@]}"; do
                actions+=("shim:$HOME/.local/bin/$tool_command")
            done
        done
        for ((index = 0; index < ${#pin_names[@]}; index++)); do
            name="${pin_names[index]}"
            if declare -F "demmsoo_tool_${name}" >/dev/null; then
                "demmsoo_tool_${name}"
                for tool_command in "${TOOL_COMMANDS[@]}"; do
                    actions+=("shim:$HOME/.local/bin/$tool_command")
                done
            else
                actions+=("shim:$HOME/.local/bin/$name")
            fi
        done
        if [[ $json == true ]]; then
            printf '{"schema":"demmsoo.add.v1","dry_run":true,"actions":['
            for ((index = 0; index < ${#actions[@]}; index++)); do
                if ((index > 0)); then
                    printf ','
                fi
                printf '"%s"' "$(json_escape "${actions[index]}")"
            done
            printf ']}\n'
        else
            for argument in "${actions[@]}"; do
                printf '  %s\n' "$argument"
            done
            printf '%s\n' 'Dry run: nothing was installed.'
        fi
        exit 0
    fi

    for ((index = 0; index < ${#pin_names[@]}; index++)); do
        name="${pin_names[index]}"
        image_ref="${pin_images[index]}"
        was_defined=''
        if declare -F "demmsoo_tool_${name}" >/dev/null; then
            was_defined=1
            "demmsoo_tool_${name}"
            info "pinning $name to $image_ref (saved in ${DEMMSOO_CUSTOM_TOOLS#"$HOME"/})"
        else
            TOOL_NAME="$name"
            TOOL_COMMANDS=("$name")
            TOOL_CONTAINER_COMMAND=''
            TOOL_ENTRYPOINT=''
            TOOL_USER='host'
            TOOL_ENV=()
            TOOL_MOUNTS=()
            TOOL_CACHE_NAME=''
            TOOL_CACHE_MOUNT=''
            TOOL_CACHE_ENV=()
            TOOL_SERVER_TRIGGER=''
            TOOL_SERVER_ENGINE=''
            TOOL_SERVER_ADAPTERS=()
            TOOL_HOOKS=()
            TOOL_RUN=()
            info "defining $name from $image_ref (saved in ${DEMMSOO_CUSTOM_TOOLS#"$HOME"/})"
        fi
        TOOL_IMAGE="$image_ref"
        if [[ -n $was_defined ]]; then
            if declare -f "demmsoo_tool_${name}" | grep -Fq 'demmsoo_replay_custom'; then
                custom_tool_snapshot "$name"
            else
                custom_tool_snapshot "$name" pin-only
            fi
        else
            custom_tool_snapshot "$name" override-only
        fi
        requested+=("$name")
    done

    # Re-parse the file just written so PIN_* covers every custom tool with
    # the section indexes the parser produced.
    PIN_SECTIONS=()
    PIN_INDEX=()
    DEMMSOO_CUSTOM_DEFINED=()
    load_custom_tools

    mkdir -p "$HOME/.local/bin"

    for tool_name in "${requested[@]}"; do
        "demmsoo_tool_${tool_name}"
        for tool_command in "${TOOL_COMMANDS[@]}"; do
            destination="$HOME/.local/bin/$tool_command"

            if [[ -e $destination || -L $destination ]]; then
                if [[ -f $destination ]] && grep -Fq '.demmsoo-dispatcher' "$destination" 2>/dev/null; then
                    info "shim already installed, updating: $destination"
                else
                    printf 'demmsoo: refusing to overwrite existing file: %s\n' "$destination" >&2
                    continue
                fi
            else
                info "installing shim: $destination"
            fi

            shim_content="$(demmsoo_shim_template)"
            temporary_file="$(mktemp "${destination}.XXXXXX")"
            printf '%s\n' "$shim_content" >"$temporary_file"
            chmod 755 "$temporary_file"
            mv -f "$temporary_file" "$destination"
        done
    done
}

# Remove a tool: remove its shims, derived images, base image and cache bucket.
# A shared resource is removed only when no remaining tool uses it. Project
# files (.demmsoo.ini, .demmsoo.sh, .demmsoo.lock) are never touched.
handle_demmsoo_remove() {
    local -a arguments=("$@")
    local -a requested=() removed=() available=()
    local -a remaining_images=() remaining_names=() remaining_caches=()
    local -a actions=() notes=()
    local all=false dry_run=false json=false argument tool_name tool_command destination
    local image_id image_name running cache_dir keep pinned index

    for argument in "${arguments[@]}"; do
        case "$argument" in
        --all) all=true ;;
        --dry-run | -n) dry_run=true ;;
        --json)
            json=true
            dry_run=true
            ;;
        -h | --help)
            subcommand_usage remove
            ;;
        -*)
            usage_error "unknown demmsoo remove option: $argument"
            ;;
        *)
            requested+=("$argument")
            ;;
        esac
    done

    if [[ $all != true && ${#requested[@]} -eq 0 ]]; then
        usage_error 'demmsoo remove requires at least one tool name (or --all).'
    fi

    for tool_name in $(demmsoo_all_tools); do
        available+=("$tool_name")
        if [[ $all == true ]]; then
            removed+=("$tool_name")
        fi
    done

    if [[ $all != true ]]; then
        for tool_name in "${requested[@]}"; do
            if ! declare -F "demmsoo_tool_${tool_name}" >/dev/null; then
                usage_error "unknown tool: $tool_name. Available tools: ${available[*]}."
            fi
            removed+=("$tool_name")
        done
    fi

    # Resources still used by tools that remain installed.
    for tool_name in "${available[@]}"; do
        keep=true
        for argument in "${removed[@]}"; do
            if [[ $argument == "$tool_name" ]]; then
                keep=false
            fi
        done
        if [[ $keep != true ]]; then
            continue
        fi
        if declare -F "demmsoo_tool_${tool_name}" >/dev/null; then
            "demmsoo_tool_${tool_name}"
            remaining_images+=("$TOOL_IMAGE")
            remaining_names+=("$TOOL_NAME")
            if [[ -n $TOOL_CACHE_NAME ]]; then
                remaining_caches+=("$TOOL_CACHE_NAME")
            fi
        fi
    done

    for tool_name in "${removed[@]}"; do
        "demmsoo_tool_${tool_name}"

        # Shims: only files that are demmsoo shims are removed.
        for tool_command in "${TOOL_COMMANDS[@]}"; do
            destination="$HOME/.local/bin/$tool_command"
            if [[ -e $destination ]]; then
                if [[ -f $destination ]] && grep -Fq '.demmsoo-dispatcher' "$destination" 2>/dev/null; then
                    actions+=("shim:$destination")
                else
                    notes+=("shim: $destination is not a demmsoo shim; skipped.")
                fi
            fi
        done

        # Custom definition: a tool defined by "demmsoo add NAME:IMAGE" (or
        # pinned with "demmsoo add NAME --image IMAGE") lives in the
        # custom-tools file. Removing the tool must forget the definition
        # too, otherwise it stays registered and keeps showing up in
        # "demmsoo list --all" after its shim is gone.
        if [[ " ${DEMMSOO_CUSTOM_DEFINED[*]} " == *" $tool_name "* ]]; then
            actions+=("definition:$tool_name")
        fi

        # Cache bucket: shared buckets are kept while any tool uses them.
        if [[ -n $TOOL_CACHE_NAME ]]; then
            keep=true
            for argument in "${remaining_caches[@]}"; do
                if [[ $argument == "$TOOL_CACHE_NAME" ]]; then
                    keep=false
                fi
            done
            if [[ $keep == true ]]; then
                cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/demmsoo/$TOOL_CACHE_NAME"
                if [[ -d $cache_dir ]]; then
                    actions+=("cache:$cache_dir")
                fi
            fi
        fi

        if command -v docker >/dev/null 2>&1; then
            # Derived images (demmsoo/<name>:<digest>): removed only while no
            # remaining tool shares the same canonical name.
            keep=true
            for argument in "${remaining_names[@]}"; do
                if [[ $argument == "$TOOL_NAME" ]]; then
                    keep=false
                fi
            done
            if [[ $keep == true ]]; then
                while IFS= read -r image_name; do
                    if [[ -n $image_name ]]; then
                        actions+=("image:$image_name")
                    fi
                done < <(docker images "demmsoo/$TOOL_NAME" --format '{{.Repository}}:{{.Tag}}' 2>/dev/null || true)
            fi

            # Base image: removed only when no remaining tool references it,
            # no container is using it and the project lockfile does not pin
            # it.
            keep=true
            for argument in "${remaining_images[@]}"; do
                if [[ $argument == "$TOOL_IMAGE" ]]; then
                    keep=false
                fi
            done
            if [[ $keep == true ]]; then
                pinned=false
                if [[ -n $PROJECT_LOCKFILE ]]; then
                    local index
                    for ((index = 0; index < ${#INI_SECTIONS[@]}; index++)); do
                        for tool_command in "${TOOL_COMMANDS[@]}"; do
                            if [[ ${INI_SECTIONS[index]} == "$tool_command" ]]; then
                                pinned=true
                            fi
                        done
                    done
                fi
                if [[ $pinned == true ]]; then
                    notes+=("image: $TOOL_IMAGE is pinned by the project lockfile; not removed.")
                else
                    image_id="$(docker images --format '{{.ID}}' -- "$TOOL_IMAGE" 2>/dev/null | head -1 || true)"
                    if [[ -n $image_id ]]; then
                        running="$(docker ps --filter ancestor="$image_id" --format '{{.ID}}' 2>/dev/null | head -1 || true)"
                        if [[ -n $running ]]; then
                            notes+=("image: $TOOL_IMAGE is in use by a running container; not removed.")
                        else
                            actions+=("image:$TOOL_IMAGE")
                        fi
                    fi
                fi
            fi
        fi
    done

    if [[ $json == true ]]; then
        printf '{"schema":"demmsoo.remove.v1","dry_run":%s,"tools":[' "$dry_run"
        for ((index = 0; index < ${#removed[@]}; index++)); do
            if ((index > 0)); then
                printf ','
            fi
            printf '"%s"' "$(json_escape "${removed[index]}")"
        done
        printf '],"actions":['
        for ((index = 0; index < ${#actions[@]}; index++)); do
            if ((index > 0)); then
                printf ','
            fi
            printf '"%s"' "$(json_escape "${actions[index]}")"
        done
        printf '],"notes":['
        for ((index = 0; index < ${#notes[@]}; index++)); do
            if ((index > 0)); then
                printf ','
            fi
            printf '"%s"' "$(json_escape "${notes[index]}")"
        done
        printf ']}\n'
        if [[ $dry_run == true ]]; then
            exit 0
        fi
    elif [[ $DEMMSOO_QUIET != true ]]; then
        printf 'Removing: %s\n' "${removed[*]}"
        printf '%s\n' '-------------------------------'
        if [[ ${#actions[@]} -eq 0 ]]; then
            printf '%s\n' 'Nothing to remove.'
        else
            for argument in "${actions[@]}"; do
                if [[ ${argument%%:*} == definition ]]; then
                    printf '  remove: definition of %s (%s)\n' "${argument#*:}" "${DEMMSOO_CUSTOM_TOOLS#"$HOME"/}"
                else
                    printf '  remove: %s\n' "${argument#*:}"
                fi
            done
        fi
        for argument in "${notes[@]}"; do
            printf '  note:   %s\n' "$argument"
        done
        printf '%s\n' '-------------------------------'

        if [[ $dry_run == true ]]; then
            printf '%s\n' 'Dry run: nothing was removed.'
            exit 0
        fi
    fi

    if [[ $dry_run == true ]]; then
        exit 0
    fi

    if [[ ${#actions[@]} -eq 0 ]]; then
        exit 0
    fi

    for argument in "${actions[@]}"; do
        case "${argument%%:*}" in
        shim)
            rm -f "${argument#*:}" || true
            ;;
        definition)
            custom_tool_forget "${argument#*:}"
            ;;
        cache)
            rm -rf "${argument#*:}" || true
            ;;
        image)
            docker rmi -f "${argument#*:}" >/dev/null 2>&1 || true
            ;;
        esac
    done

    if [[ $json != true && $DEMMSOO_QUIET != true ]]; then
        printf '%s\n' 'Remove complete.'
        printf '%s\n' 'Project files (.demmsoo.ini, .demmsoo.sh, .demmsoo.lock) were left untouched.'
    fi
}

handle_demmsoo_run() {
    local -a arguments=("$@")
    local index argument
    local run_image=''
    local run_entrypoint=''
    local run_dry_run=false run_json=false
    local run_network='' run_pull='' run_user='' run_workdir=''
    local run_read_only=false

    tool_user='host'
    tool_entrypoint=''
    tool_env=()
    tool_mounts=()
    cache_name=''
    tool_cache_mount=''
    tool_cache_env=()
    tool_server_trigger=''
    tool_server_engine=''
    # Metadata only: consumed by tool definitions, not by demmsoo run.
    # shellcheck disable=SC2034
    tool_server_adapters=()
    tool_hooks=()
    tool_run=()

    # Global --quiet: suppress informational messages, keep errors and warnings.
    while [[ ${arguments[0]:-} == '--quiet' ]]; do
        DEMMSOO_QUIET=true
        arguments=("${arguments[@]:1}")
    done

    case "${arguments[0]:-}" in
    '')
        # Bare "demmsoo": show the main help instead of an unknown-subcommand
        # error, so the first probe of the CLI is useful.
        usage
        exit 0
        ;;
    run) ;;
    add)
        handle_demmsoo_add "${arguments[@]:1}"
        exit 0
        ;;
    list)
        handle_demmsoo_list "${arguments[@]:1}"
        exit 0
        ;;
    search)
        handle_demmsoo_search "${arguments[@]:1}"
        exit 0
        ;;
    remove)
        handle_demmsoo_remove "${arguments[@]:1}"
        exit 0
        ;;
    config)
        handle_demmsoo_config "${arguments[@]:1}"
        exit 0
        ;;
    allow)
        handle_demmsoo_allow "${arguments[@]:1}"
        exit 0
        ;;
    deny)
        handle_demmsoo_deny "${arguments[@]:1}"
        exit 0
        ;;
    lock)
        handle_demmsoo_lock "${arguments[@]:1}"
        exit 0
        ;;
    doctor)
        handle_demmsoo_doctor "${arguments[@]:1}"
        exit $?
        ;;
    skill)
        handle_demmsoo_skill "${arguments[@]:1}"
        exit $?
        ;;
    completion)
        handle_demmsoo_completion "${arguments[@]:1}"
        exit $?
        ;;
    help)
        if [[ -n ${arguments[1]:-} ]]; then
            case "${arguments[1]}" in
            add | list | search | run | remove | config | allow | deny | lock | doctor | skill | completion)
                subcommand_usage "${arguments[1]}"
                ;;
            *)
                usage_error "unknown demmsoo subcommand: ${arguments[1]}. Supported: add, allow, completion, config, deny, doctor, list, lock, remove, run, search, skill."
                ;;
            esac
        fi
        usage
        exit 0
        ;;
    --version)
        printf 'demmsoo %s\n' "$DEMMSOO_VERSION"
        exit 0
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        usage_error "unknown demmsoo subcommand: ${arguments[0]:-}. Supported: add, allow, completion, config, deny, doctor, list, lock, remove, run, search, skill."
        ;;
    esac

    for ((index = 1; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"

        case "$argument" in
        -h | --help)
            subcommand_usage run
            ;;
        --image | -i)
            ((index + 1 < ${#arguments[@]})) || usage_error '--image requires a value.'
            run_image="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --image=*)
            run_image="${argument#*=}"
            ;;
        --entrypoint)
            ((index + 1 < ${#arguments[@]})) || usage_error '--entrypoint requires a value.'
            run_entrypoint="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --entrypoint=*)
            run_entrypoint="${argument#*=}"
            ;;
        --env | -e)
            ((index + 1 < ${#arguments[@]})) || usage_error '--env requires a value.'
            tool_env+=("${arguments[index + 1]}")
            index=$((index + 1))
            ;;
        --env=*)
            tool_env+=("${argument#*=}")
            ;;
        --mount | -m)
            ((index + 1 < ${#arguments[@]})) || usage_error '--mount requires a value.'
            tool_mounts+=("${arguments[index + 1]}")
            index=$((index + 1))
            ;;
        --mount=*)
            tool_mounts+=("${argument#*=}")
            ;;
        --dry-run | -n)
            run_dry_run=true
            ;;
        --json)
            run_json=true
            ;;
        --network)
            ((index + 1 < ${#arguments[@]})) || usage_error '--network requires a value.'
            run_network="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --network=*)
            run_network="${argument#*=}"
            ;;
        --pull)
            ((index + 1 < ${#arguments[@]})) || usage_error '--pull requires a value.'
            run_pull="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --pull=*)
            run_pull="${argument#*=}"
            ;;
        --user)
            ((index + 1 < ${#arguments[@]})) || usage_error '--user requires a value.'
            run_user="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --user=*)
            run_user="${argument#*=}"
            ;;
        --workdir)
            ((index + 1 < ${#arguments[@]})) || usage_error '--workdir requires a value.'
            run_workdir="${arguments[index + 1]}"
            index=$((index + 1))
            ;;
        --workdir=*)
            run_workdir="${argument#*=}"
            ;;
        --read-only)
            run_read_only=true
            ;;
        --)
            ((index + 1 < ${#arguments[@]})) || usage_error 'demmsoo run requires a command after --.'
            [[ -n $run_image ]] || usage_error 'demmsoo run requires --image.'
            [[ $run_image =~ ^[A-Za-z0-9][A-Za-z0-9._:/-]*$ ]] || usage_error "Invalid image: $run_image."

            image="$run_image"
            container_command=''
            tool_entrypoint="$run_entrypoint"
            command_args=("${arguments[@]:index+1}")
            RUN_DRY_RUN="$run_dry_run"
            RUN_JSON="$run_json"
            RUN_NETWORK="$run_network"
            RUN_PULL="$run_pull"
            RUN_USER="$run_user"
            RUN_WORKDIR="$run_workdir"
            RUN_READ_ONLY="$run_read_only"
            return 0
            ;;
        *)
            usage_error "unknown demmsoo run option: $argument"
            ;;
        esac
    done

    usage_error 'demmsoo run requires a command after --.'
}

# demmsoo run sandbox options: set by handle_demmsoo_run, empty for shims.
RUN_DRY_RUN=false
RUN_JSON=false
RUN_NETWORK=''
RUN_PULL=''
RUN_USER=''
RUN_WORKDIR=''
RUN_READ_ONLY=false

if [[ $command_name == 'demmsoo' ]]; then
    handle_demmsoo_run "${command_args[@]}"
else
    resolve_tool
    ensure_tool_image
fi

working_dir="$PWD"
interactive=()
if [[ -t 0 && -t 1 ]]; then
    interactive=(-it)
elif [[ ! -t 0 ]]; then
    interactive=(-i)
fi

user_options=(-u "$(id -u):$(id -g)")
if [[ $tool_user == root ]]; then
    user_options=()
fi
if [[ -n $RUN_USER ]]; then
    user_options=(-u "$RUN_USER")
fi

entrypoint_options=()
if [[ -n $tool_entrypoint ]]; then
    entrypoint_options=(--entrypoint "$tool_entrypoint")
fi

docker_options=()
if [[ -n $RUN_NETWORK ]]; then
    docker_options+=(--network "$RUN_NETWORK")
fi
if [[ -n $RUN_PULL ]]; then
    docker_options+=(--pull "$RUN_PULL")
fi
if [[ $RUN_READ_ONLY == true ]]; then
    docker_options+=(--read-only)
fi
volume_options=(-v "$working_dir:$working_dir" -w "${RUN_WORKDIR:-$working_dir}")
for tool_mount in "${tool_mounts[@]}"; do
    # Warn (not block): mounting system paths is legitimate for advanced use,
    # but a mount source of / or a system directory exposes the host to the
    # container. The user must see it before it happens.
    if [[ $tool_mount == /*:* && $tool_mount != "$working_dir"* ]]; then
        case "${tool_mount%%:*}" in
        / | /etc | /var | /usr | /bin | /sbin | /lib | /lib64 | /boot | /root | /home)
            printf 'demmsoo: warning: mounting system path %s into the container.\n' "${tool_mount%%:*}" >&2
            ;;
        esac
    fi
    volume_options+=(-v "$tool_mount")
done
environment_options=(-e SHELL=/bin/sh -e HOME=/tmp)
for tool_env_pair in "${tool_env[@]}"; do
    environment_options+=(-e "$tool_env_pair")
done

if [[ -n $cache_name ]]; then
    cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/demmsoo/$cache_name"
    mkdir -p "$cache_dir"

    volume_options+=(-v "$cache_dir:$tool_cache_mount")
    for cache_env in "${tool_cache_env[@]}"; do
        environment_options+=(-e "$cache_env")
    done
fi

add_publish() {
    local mapping="$1"
    local host_port
    local container_port

    if [[ $mapping =~ ^[1-9][0-9]{0,4}:[1-9][0-9]{0,4}$ ]]; then
        host_port="${mapping%%:*}"
        container_port="${mapping##*:}"
    elif [[ $mapping =~ ^[1-9][0-9]{0,4}$ ]]; then
        host_port="$mapping"
        container_port="$mapping"
    else
        usage_error "Invalid port mapping: $mapping. Use PORT or HOST_PORT:CONTAINER_PORT."
    fi

    if ((host_port > 65535 || container_port > 65535)); then
        usage_error 'Port values must be between 1 and 65535.'
    fi

    PUBLISHED_HOST_PORT="$host_port"
    docker_options+=(-p "127.0.0.1:$host_port:$container_port")
}

for ((index = 0; index < ${#wrapper_options[@]}; index++)); do
    case "${wrapper_options[index]}" in
    --demmsoo-root)
        user_options=()
        ;;
    --demmsoo-port)
        ((index + 1 < ${#wrapper_options[@]})) || usage_error '--demmsoo-port requires a value.'
        add_publish "${wrapper_options[index + 1]}"
        index=$((index + 1))
        ;;
    esac
done

is_valid_port() {
    local port="$1"
    [[ $port =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535))
}

is_loopback_host() {
    case "$1" in
    '' | localhost | 127.* | ::1 | \[::1\]) return 0 ;;
    *) return 1 ;;
    esac
}

parse_endpoint() {
    local endpoint="$1"
    ENDPOINT_HOST=''
    ENDPOINT_PORT=''

    case "$endpoint" in
    tcp://* | http://* | https://*) endpoint="${endpoint#*://}" ;;
    esac

    if [[ $endpoint =~ ^\[([^]]+)\]:([0-9]+)$ ]]; then
        ENDPOINT_HOST="${BASH_REMATCH[1]}"
        ENDPOINT_PORT="${BASH_REMATCH[2]}"
    elif [[ $endpoint =~ ^([^:]+):([0-9]+)$ ]]; then
        ENDPOINT_HOST="${BASH_REMATCH[1]}"
        ENDPOINT_PORT="${BASH_REMATCH[2]}"
    elif [[ $endpoint =~ ^:([0-9]+)$|^([0-9]+)$ ]]; then
        ENDPOINT_PORT="${BASH_REMATCH[1]:-${BASH_REMATCH[2]}}"
    else
        return 1
    fi

    is_valid_port "$ENDPOINT_PORT"
}

normalize_host() {
    if is_loopback_host "$1"; then
        printf '%s\n' '0.0.0.0'
    else
        printf '%s\n' "$1"
    fi
}

ensure_publish_for_port() {
    if [[ $publish_requested == false ]]; then
        add_publish "$1"
        publish_requested=true
    fi
}

append_server_args() {
    if [[ $command_name == npm && ${command_args[0]:-} =~ ^(run|run-script|start)$ ]]; then
        if ! printf '%s\n' "${command_args[@]}" | grep -Fqx -- '--'; then
            command_args=("${command_args[0]}" "${command_args[1]:-}" -- "${command_args[@]:2}")
        fi
    fi
    command_args+=("$@")
}

set_adapter_spec() {
    ADAPTER_HOST_LONG=''
    ADAPTER_HOST_SHORT=''
    ADAPTER_PORT_LONG=''
    ADAPTER_PORT_SHORT=''
    ADAPTER_SERVER_PORT=''

    # Custom adapters (defined in the configuration files) win over the
    # built-in table.
    if declare -F demmsoo_custom_adapter_spec >/dev/null &&
        demmsoo_custom_adapter_spec "$ADAPTER"; then
        :
    else
        demmsoo_adapter_spec "$ADAPTER" || return 1
    fi

    # The effective port starts as the adapter default and may be
    # overridden by the command arguments (extract_port_from_args,
    # normalize_standard_server_options, normalize_listen_options).
    SERVER_PORT="$ADAPTER_SERVER_PORT"
}

extract_port_from_args() {
    local -a arguments=("$@")
    local index argument value

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        if [[ $argument == "$ADAPTER_PORT_LONG" || (-n $ADAPTER_PORT_SHORT && $argument == "$ADAPTER_PORT_SHORT") ]]; then
            value="${arguments[index + 1]:-}"
            is_valid_port "$value" && SERVER_PORT="$value"
        elif [[ -n $ADAPTER_PORT_LONG && $argument == "$ADAPTER_PORT_LONG"=* ]]; then
            value="${argument#*=}"
            is_valid_port "$value" && SERVER_PORT="$value"
        fi
    done
}

normalize_standard_server_options() {
    local -a arguments=("${command_args[@]}")
    local index argument value normalized_host
    local has_host=false
    local has_port=false

    [[ -n $ADAPTER_HOST_LONG && -n $ADAPTER_PORT_LONG ]] || error "Adapter $ADAPTER does not support standard host/port options."

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        if [[ $argument == "$ADAPTER_HOST_LONG" || (-n $ADAPTER_HOST_SHORT && $argument == "$ADAPTER_HOST_SHORT") ]]; then
            has_host=true
            value="${arguments[index + 1]:-}"
            [[ -n $value && $value != -* ]] && command_args[index + 1]="$(normalize_host "$value")"
        elif [[ $argument == "$ADAPTER_HOST_LONG"=* ]]; then
            normalized_host="$(normalize_host "${argument#*=}")"
            command_args[index]="$ADAPTER_HOST_LONG=$normalized_host"
            has_host=true
        elif [[ $argument == "$ADAPTER_PORT_LONG" || (-n $ADAPTER_PORT_SHORT && $argument == "$ADAPTER_PORT_SHORT") ]]; then
            has_port=true
            value="${arguments[index + 1]:-}"
            is_valid_port "$value" && SERVER_PORT="$value"
        elif [[ $argument == "$ADAPTER_PORT_LONG"=* ]]; then
            has_port=true
            value="${argument#*=}"
            is_valid_port "$value" && SERVER_PORT="$value"
        fi
    done

    is_valid_port "$SERVER_PORT" || error "Could not determine a valid port for adapter $ADAPTER. Use --demmsoo-port explicitly."
    ensure_publish_for_port "$SERVER_PORT"
    [[ $has_host == true ]] || append_server_args "$ADAPTER_HOST_LONG" '0.0.0.0'
    [[ $has_port == true ]] || append_server_args "$ADAPTER_PORT_LONG" "$SERVER_PORT"
    if [[ $ADAPTER == react-scripts ]]; then
        environment_options+=(-e HOST=0.0.0.0 -e PORT="$SERVER_PORT")
    fi
    server_active=true
    return 0
}

normalize_listen_options() {
    local -a arguments=("${command_args[@]}")
    local index argument value normalized_endpoint
    local has_listen=false
    local has_no_clipboard=false

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        if [[ $argument == '-n' || $argument == '--no-clipboard' ]]; then
            has_no_clipboard=true
        elif [[ $argument == '-l' || $argument == '--listen' ]]; then
            has_listen=true
            value="${arguments[index + 1]:-}"
            if parse_endpoint "$value"; then
                ensure_publish_for_port "$ENDPOINT_PORT"
                # serve requires the tcp:// scheme: a bare host:port is parsed
                # as a URL protocol and rejected.
                normalized_endpoint="tcp://$(normalize_host "$ENDPOINT_HOST"):$ENDPOINT_PORT"
                command_args[index + 1]="$normalized_endpoint"
                SERVER_PORT="$ENDPOINT_PORT"
            fi
        elif [[ $argument == '--listen='* ]]; then
            has_listen=true
            if parse_endpoint "${argument#*=}"; then
                ensure_publish_for_port "$ENDPOINT_PORT"
                normalized_endpoint="tcp://$(normalize_host "$ENDPOINT_HOST"):$ENDPOINT_PORT"
                command_args[index]="--listen=$normalized_endpoint"
                SERVER_PORT="$ENDPOINT_PORT"
            fi
        fi
    done

    if [[ $has_listen == false ]]; then
        is_valid_port "$SERVER_PORT" || error "Could not determine a valid port for adapter $ADAPTER. Use --demmsoo-port explicitly."
        ensure_publish_for_port "$SERVER_PORT"
        append_server_args '--listen' "tcp://0.0.0.0:$SERVER_PORT"
    fi

    # The container has no clipboard: serve would print an error on startup.
    if [[ $has_no_clipboard == false ]]; then
        append_server_args '--no-clipboard'
    fi

    server_active=true
}

normalize_python_http_server_options() {
    local -a arguments=("${command_args[@]}")
    local index argument value
    local module_index=-1
    local port=''

    # Locate the http.server module: "-m http.server" or "-mhttp.server".
    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        if [[ $argument == '-m' && ${arguments[index + 1]:-} == 'http.server' ]]; then
            module_index=$((index + 1))
            break
        elif [[ $argument == '-mhttp.server' ]]; then
            module_index=$index
            break
        fi
    done

    if ((module_index < 0)); then
        return 0
    fi

    # Scan the arguments after the module: normalize the bind address and
    # read the positional port. Options that take a value are skipped so
    # their value is not mistaken for the port.
    for ((index = module_index + 1; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        case "$argument" in
        -b | --bind)
            value="${arguments[index + 1]:-}"
            if [[ -n $value && $value != -* ]]; then
                command_args[index + 1]="$(normalize_host "$value")"
                index=$((index + 1))
            fi
            ;;
        --bind=*)
            command_args[index]="--bind=$(normalize_host "${argument#*=}")"
            ;;
        -b=*)
            command_args[index]="-b=$(normalize_host "${argument#*=}")"
            ;;
        -b?*)
            command_args[index]="-b$(normalize_host "${argument#-b}")"
            ;;
        -d | --directory | -p | --protocol)
            index=$((index + 1))
            ;;
        --directory=* | --protocol=* | -d=* | -p=*) ;;
        -*) ;;
        *)
            if [[ -z $port ]] && is_valid_port "$argument"; then
                port="$argument"
            fi
            ;;
        esac
    done

    if [[ -z $port ]]; then
        port="$SERVER_PORT"
    fi
    is_valid_port "$port" || error "Could not determine a valid port for adapter $ADAPTER. Use --demmsoo-port explicitly."
    ensure_publish_for_port "$port"
    server_active=true
    return 0
}

adapt_server_endpoint() {
    local trigger="$1"
    local -a arguments=("${command_args[@]}")
    local index argument endpoint normalized_endpoint

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        if [[ $argument == "$trigger" ]]; then
            endpoint="${arguments[index + 1]:-}"
            if parse_endpoint "$endpoint"; then
                ensure_publish_for_port "$ENDPOINT_PORT"
                normalized_endpoint="$(normalize_host "$ENDPOINT_HOST"):$ENDPOINT_PORT"
                command_args[index + 1]="$normalized_endpoint"
                server_active=true
            fi
            return 0
        elif [[ $argument == "$trigger"* && $argument != "$trigger" ]]; then
            endpoint="${argument#"$trigger"}"
            if parse_endpoint "$endpoint"; then
                ensure_publish_for_port "$ENDPOINT_PORT"
                normalized_endpoint="$(normalize_host "$ENDPOINT_HOST"):$ENDPOINT_PORT"
                command_args[index]="$trigger$normalized_endpoint"
                server_active=true
            fi
            return 0
        fi
    done
}

detect_adapter_in_args() {
    local -a arguments=("$@")
    local index subcommand base argument
    ADAPTER=''

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        base="${argument##*/}"
        base="${base%.js}"
        base="${base%.cjs}"
        base="${base%.mjs}"

        case "$base" in
        vite)
            subcommand="${arguments[index + 1]:-}"
            [[ $subcommand == build ]] && continue
            [[ $subcommand == preview ]] && ADAPTER='vite-preview' || ADAPTER='vite'
            return 0
            ;;
        next)
            for ((subcommand = index + 1; subcommand < ${#arguments[@]}; subcommand++)); do
                [[ ${arguments[subcommand]} == dev || ${arguments[subcommand]} == start ]] && ADAPTER='next' && return 0
            done
            ;;
        ng)
            [[ ${arguments[index + 1]:-} == serve ]] && ADAPTER='angular' && return 0
            ;;
        webpack | webpack-dev-server | rspack)
            if [[ $base == webpack || $base == rspack ]]; then
                [[ ${arguments[index + 1]:-} != serve ]] && continue
            fi
            ADAPTER="$base"
            return 0
            ;;
        parcel)
            [[ ${arguments[index + 1]:-} == build ]] && continue
            ADAPTER='parcel'
            return 0
            ;;
        storybook)
            [[ ${arguments[index + 1]:-} == dev || ${arguments[index + 1]:-} == start ]] && ADAPTER='storybook' && return 0
            ;;
        astro)
            [[ ${arguments[index + 1]:-} == dev || ${arguments[index + 1]:-} == preview ]] && ADAPTER='astro' && return 0
            ;;
        nuxt)
            [[ ${arguments[index + 1]:-} == dev || ${arguments[index + 1]:-} == start || ${arguments[index + 1]:-} == preview ]] && ADAPTER='nuxt' && return 0
            ;;
        vue-cli-service)
            [[ ${arguments[index + 1]:-} == serve ]] && ADAPTER='vue-cli-service' && return 0
            ;;
        react-scripts)
            [[ ${arguments[index + 1]:-} == start ]] && ADAPTER='react-scripts' && return 0
            ;;
        docusaurus)
            [[ ${arguments[index + 1]:-} == start || ${arguments[index + 1]:-} == serve ]] && ADAPTER='docusaurus' && return 0
            ;;
        wrangler)
            [[ ${arguments[index + 1]:-} == dev ]] && ADAPTER='wrangler' && return 0
            ;;
        serve)
            ADAPTER='serve'
            return 0
            ;;
        http-server)
            ADAPTER='http-server'
            return 0
            ;;
        browser-sync)
            [[ ${arguments[index + 1]:-} == start ]] && ADAPTER='browser-sync' && return 0
            ;;
        esac
    done

    return 1
}

read_package_json_script() {
    local script_name="$1"
    [[ -f "$working_dir/package.json" ]] || return 1

    docker run --rm -v "$working_dir:/workspace:ro" -w /workspace "$image" \
        node -e 'const fs=require("fs"); const p=JSON.parse(fs.readFileSync("package.json","utf8")); const script=p.scripts?.[process.argv[1]]; if (script) process.stdout.write(script);' \
        "$script_name" 2>/dev/null
}

detect_package_json_adapter() {
    local script_name script_text
    local -a script_arguments=()

    case "${command_args[0]:-}" in
    run | run-script) script_name="${command_args[1]:-}" ;;
    start) script_name='start' ;;
    exec | x)
        detect_adapter_in_args "${command_args[@]:1}" || true
        return 0
        ;;
    *) return 0 ;;
    esac

    [[ -n ${script_name:-} ]] || return 0
    script_text="$(read_package_json_script "$script_name" || true)"
    [[ -n $script_text ]] || return 0

    read -r -a script_arguments <<<"$script_text"
    detect_adapter_in_args "${script_arguments[@]}" || true
    [[ -n $ADAPTER ]] || return 0
    set_adapter_spec
    extract_port_from_args "${script_arguments[@]}"
}

ADAPTER=''
# Effective server port: starts as the adapter default (ADAPTER_SERVER_PORT,
# set by set_adapter_spec) and is overridden when the command arguments
# carry an explicit port.
SERVER_PORT=''

run_tool_hooks() {
    local hook_entry hook_command hook_function

    for hook_entry in "${tool_hooks[@]}"; do
        hook_command="${hook_entry%%=*}"
        hook_function="${hook_entry#*=}"
        [[ $hook_command == "$command_name" ]] || continue
        if declare -F "$hook_function" >/dev/null; then
            "$hook_function" "${command_args[@]}" || true
        else
            error "tool hook not found: $hook_function"
        fi
    done
}

if [[ -n $tool_server_trigger ]]; then
    case "$tool_server_engine" in
    endpoint) adapt_server_endpoint "$tool_server_trigger" ;;
    *) error "unsupported server engine: $tool_server_engine" ;;
    esac
fi

run_tool_hooks

if [[ -n $ADAPTER ]]; then
    set_adapter_spec
    if [[ $ADAPTER == serve ]]; then
        normalize_listen_options
    elif [[ $ADAPTER == python-http-server ]]; then
        normalize_python_http_server_options
    else
        normalize_standard_server_options
    fi
fi

# The server inside the container must listen on 0.0.0.0, so its own
# startup banner shows 0.0.0.0. The host can only reach the published
# loopback port: print the address the user can actually open.
if [[ $server_active == true && -n $PUBLISHED_HOST_PORT ]]; then
    server_url="http://127.0.0.1:$PUBLISHED_HOST_PORT"
    if [[ -t 2 && -z ${NO_COLOR:-} ]]; then
        printf '\n\033[1;32mdemmsoo: serving on %s  \033[0m\n\n' "$server_url" >&2
    else
        printf 'demmsoo: serving on %s\n' "$server_url" >&2
    fi
fi

run_command=()
if [[ -n $container_command ]]; then
    run_command+=("$container_command")
fi
run_command+=("${command_args[@]}")

if [[ $RUN_DRY_RUN == true || $RUN_JSON == true ]]; then
    docker_command=(docker run --rm)
    docker_command+=("${interactive[@]}")
    docker_command+=("${user_options[@]}")
    docker_command+=("${entrypoint_options[@]}")
    docker_command+=("${docker_options[@]}")
    docker_command+=("${volume_options[@]}")
    docker_command+=("${environment_options[@]}")
    docker_command+=("$image")
    docker_command+=("${run_command[@]}")

    if [[ $RUN_JSON == true ]]; then
        printf '{"schema":"demmsoo.run.v1","image":"%s","command":[' "$(json_escape "$image")"
        for ((index = 0; index < ${#docker_command[@]}; index++)); do
            if ((index > 0)); then
                printf ','
            fi
            printf '"%s"' "$(json_escape "${docker_command[index]}")"
        done
        printf ']}\n'
    else
        printf '%s' "$(shell_quote "${docker_command[0]}")"
        for ((index = 1; index < ${#docker_command[@]}; index++)); do
            printf ' %s' "$(shell_quote "${docker_command[index]}")"
        done
        printf '\n'
    fi
    exit 0
fi

require_docker

exec docker run --rm \
    "${interactive[@]}" \
    "${user_options[@]}" \
    "${entrypoint_options[@]}" \
    "${docker_options[@]}" \
    "${volume_options[@]}" \
    "${environment_options[@]}" \
    "$image" \
    "${run_command[@]}"
