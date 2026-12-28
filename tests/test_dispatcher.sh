#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni

# Automated tests for the demmsoo dispatcher and tool registry.
#
# Strategy:
#   1. A fake `docker` binary records the exact arguments the dispatcher
#      assembles, so pass-through semantics (empty TOOL_CONTAINER_COMMAND) are
#      verifiable without running containers.
#   2. Real smoke tests run the actual images for the registry tools to
#      verify their entrypoints work as declared.
#
# Usage: ./tests/test_dispatcher.sh
set -Eeuo pipefail

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=$(CDPATH='' cd -- "$(dirname -- "$SCRIPT_DIR")" && pwd)

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
export TMP_DIR

FAKE_BIN="$TMP_DIR/bin"
FAKE_HOME="$TMP_DIR/home"
WORK_DIR="$TMP_DIR/work"
mkdir -p "$FAKE_BIN" "$FAKE_HOME/.local/bin" "$WORK_DIR"

cat >"$FAKE_BIN/docker" <<'DOCKER'
#!/usr/bin/env bash
if [[ "${1:-}" == image && "${2:-}" == inspect ]]; then
    if [[ "${3:-}" == demmsoo/* ]]; then
        # Derived images do not exist until a build creates their marker.
        if [[ -f "$TMP_DIR/built-${3//\//_}" ]]; then
            printf 'sha256:fakeimageid\n'
            exit 0
        fi
        exit 1
    fi
    printf 'sha256:fakeimageid\n'
    exit 0
fi
if [[ "${1:-}" == build ]]; then
    # Record the derived image tag the build produced.
    previous=''
    for arg in "$@"; do
        if [[ "$previous" == -t ]]; then
            touch "$TMP_DIR/built-${arg//\//_}"
        fi
        previous="$arg"
    done
    exit 0
fi
if [[ "${1:-}" == search ]]; then
    # Return a shuffled set of results to verify the dispatcher sorts by
    # official status (descending) then star count (descending).
    # Format: IsOfficial|StarCount|Name|Description. IsOfficial is empty
    # for non-official images, as in the real `docker search` output.
    cat <<'SEARCH_RESULTS'
|10|community/cool-tool|Community maintained tool
true|150|library/official-tool|Official tool with stars
|500|community/star-tool|Community tool with many stars
true|50|library/official-tool-2|Official tool with fewer stars
SEARCH_RESULTS
    exit 0
fi
if [[ "${1:-}" == images ]]; then
    # Simulate image listing. Derived images (demmsoo/*) exist only when a
    # "derived-<name>" marker file is present; base images always resolve.
    pattern=''
    skip_next=false
    for arg in "${@:2}"; do
        if [[ "$skip_next" == true ]]; then
            skip_next=false
            continue
        fi
        if [[ "$arg" == '--format' ]]; then
            skip_next=true
            continue
        fi
        if [[ "$arg" == -* ]]; then
            continue
        fi
        pattern="$arg"
    done
    if [[ "$pattern" == demmsoo/* ]]; then
        if [[ -f "$TMP_DIR/derived-${pattern//\//_}" ]]; then
            printf '%s:deadbeef1234\n' "$pattern"
        fi
    elif [[ -n "$pattern" ]]; then
        printf 'sha256:fakeimageid\n'
    fi
    exit 0
fi
if [[ "${1:-}" == ps ]]; then
    # No running containers.
    exit 0
fi
if [[ "${1:-}" == rmi ]]; then
    printf 'Removed\n'
    exit 0
fi
if [[ "${1:-}" == run ]]; then
    # read_package_json_script helper ('docker run ... node -e ... SCRIPT_NAME'):
    # return the content of the marker file as a fake package.json script.
    previous=''
    for arg in "$@"; do
        if [[ "$previous" == node && "$arg" == '-e' ]]; then
            if [[ -f "$TMP_DIR/npm_script.txt" ]]; then
                cat "$TMP_DIR/npm_script.txt"
            fi
            exit 0
        fi
        previous="$arg"
    done
fi
printf 'docker'
for arg in "$@"; do
    printf ' %s' "$arg"
done
printf '\n'
DOCKER
chmod +x "$FAKE_BIN/docker"

DISPATCHER="$FAKE_HOME/.local/bin/.demmsoo-dispatcher"
# Assemble the registry exactly as build.sh does, into the temporary
# directory, so the test runs against the shipped compilation of the
# per-tool definition files.
ASSEMBLED="$TMP_DIR/.demmsoo-tools.sh"
{
    cat "$REPO_DIR/tools/core.sh"
    while IFS= read -r definition_file; do
        printf '\n'
        cat "$definition_file"
    done < <(find "$REPO_DIR/tools" -mindepth 2 -maxdepth 2 -name definition.sh -print | sort)
} >"$ASSEMBLED"
cp "$ASSEMBLED" "$FAKE_HOME/.local/bin/.demmsoo-tools.sh"
cp "$REPO_DIR/dispatcher.sh" "$DISPATCHER"
chmod +x "$DISPATCHER"

export HOME="$FAKE_HOME"
export PATH="$FAKE_BIN:$PATH"
# The dispatcher resolves its config paths from XDG_CONFIG_HOME when set:
# some CI runners (GitHub Actions ubuntu images) export it, and it would
# point outside the sandbox. Pin both XDG variables to the fake home so
# the test behaves the same everywhere.
unset XDG_CONFIG_HOME
unset XDG_CACHE_HOME
# The search table adapts to the terminal width; pin it so the expected
# output is deterministic.
unset COLUMNS

failures=0
total=0

run_case_in() {
    local dir="$1" description="$2" expected="$3"
    shift 3
    total=$((total + 1))
    local actual
    actual="$(cd "$dir" && "$DISPATCHER" "$@" 2>&1 </dev/null)" || true
    if [[ $actual == "$expected" ]]; then
        printf 'PASS %s\n' "$description"
    else
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$description" "$expected" "$actual"
        failures=$((failures + 1))
    fi
}

run_case() {
    run_case_in "$WORK_DIR" "$@"
}

run_shim_case() {
    local shim_path="$1" dir="$2" description="$3" expected="$4"
    shift 4
    total=$((total + 1))
    local actual
    actual="$(cd "$dir" && "$shim_path" "$@" 2>&1 </dev/null)" || true
    if [[ $actual == "$expected" ]]; then
        printf 'PASS %s\n' "$description"
    else
        printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$description" "$expected" "$actual"
        failures=$((failures + 1))
    fi
}

uid="$(id -u)"
gid="$(id -g)"
workdir="$WORK_DIR"
prefix="docker run --rm -i -u $uid:$gid"
base="$prefix -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp"

# --- Pass-through tools: image entrypoint + verbatim args -------------------

run_case "jq --version (no duplicate binary)" \
    "$base ghcr.io/jqlang/jq:1.7.1 --version" \
    jq --version

# --- Explicit interpreter tool ---------------------------------------------

run_case "python --version (interpreter explicit)" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python --version" \
    python --version

run_case "python3 is served by the same tool" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -c print(42)" \
    python3 -c "print(42)"

# --- Regression: existing tools --------------------------------------------

run_case "php --version" \
    "$base php:8.4-alpine php --version" \
    php --version

run_case "composer install (cache)" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/composer:/tmp/composer-home -e SHELL=/bin/sh -e HOME=/tmp -e COMPOSER_HOME=/tmp/composer-home -e COMPOSER_CACHE_DIR=/tmp/composer-home/cache composer:2 composer install" \
    composer install

run_case "npm install (cache)" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npm install" \
    npm install

run_case "php -S publishes port (server trigger)" \
    "demmsoo: serving on http://127.0.0.1:9000
$prefix -p 127.0.0.1:9000:9000 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp php:8.4-alpine php -S 0.0.0.0:9000" \
    php -S 0.0.0.0:9000

# --- Wrapper options ---------------------------------------------------------

run_case "--ler runs the command as root (no -u flag)" \
    "docker run --rm -i -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp php:8.4-alpine php --version" \
    php --ler --version

run_case "--demmsoo-port HOST:CONTAINER publishes the mapping" \
    "docker run --rm -i -u $uid:$gid -p 127.0.0.1:8080:80 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp php:8.4-alpine php --version" \
    php --demmsoo-port 8080:80 --version

run_case "--demmsoo-port rejects port zero" \
    'demmsoo: Invalid port mapping: 0. Use PORT or HOST_PORT:CONTAINER_PORT.' \
    php --demmsoo-port 0 --version

run_case "--demmsoo-port rejects out-of-range ports" \
    'demmsoo: Port values must be between 1 and 65535.' \
    php --demmsoo-port 70000 --version

run_case "--demmsoo-port requires a value" \
    'demmsoo: --demmsoo-port requires a value.' \
    php --demmsoo-port

run_case "wrapper parsing stops at the first command argument" \
    "$base ghcr.io/jqlang/jq:1.7.1 --version -- --demmsoo-root" \
    jq --version -- --demmsoo-root

"$DISPATCHER" jq --leh >"$TMP_DIR/help_output" 2>&1 || true
total=$((total + 1))
if grep -Fq 'Usage:' "$TMP_DIR/help_output"; then
    printf 'PASS %s\n' "--leh prints the wrapper help"
else
    printf 'FAIL %s\n' "--leh prints the wrapper help"
    failures=$((failures + 1))
fi

# --- Help: the main help lists the subcommands, each one documents itself ---

"$DISPATCHER" demmsoo --help >"$TMP_DIR/main_help" 2>&1 || true
total=$((total + 1))
if grep -Fq 'Subcommands:' "$TMP_DIR/main_help" &&
    ! grep -Fq 'Subcommand details:' "$TMP_DIR/main_help" &&
    grep -Fq 'demmsoo SUBCOMMAND --help' "$TMP_DIR/main_help"; then
    printf 'PASS %s\n' "main help lists subcommands without their details"
else
    printf 'FAIL %s\n  actual:   %s\n' "main help lists subcommands without their details" "$(cat "$TMP_DIR/main_help")"
    failures=$((failures + 1))
fi

# "help" is not a subcommand: -h and --help already cover it.
run_case "help is not a subcommand" \
    'demmsoo: unknown demmsoo subcommand: help. Supported: add, allow, config, deny, list, lock, remove, run, search.' \
    demmsoo help

for subcommand in add list search run remove config allow deny lock; do
    "$DISPATCHER" demmsoo "$subcommand" --help >"$TMP_DIR/sub_help" 2>&1 || true
    total=$((total + 1))
    if grep -Fq "Usage: demmsoo $subcommand" "$TMP_DIR/sub_help"; then
        printf 'PASS %s\n' "demmsoo $subcommand --help documents the subcommand"
    else
        printf 'FAIL %s\n  actual:   %s\n' "demmsoo $subcommand --help documents the subcommand" "$(cat "$TMP_DIR/sub_help")"
        failures=$((failures + 1))
    fi
done

# The add help carries the three forms that used to live in the main help.
"$DISPATCHER" demmsoo add --help >"$TMP_DIR/add_help" 2>&1 || true
total=$((total + 1))
if grep -Fq 'demmsoo add NAME:IMAGE_TAG' "$TMP_DIR/add_help" &&
    grep -Fq 'demmsoo add NAME --image IMAGE' "$TMP_DIR/add_help"; then
    printf 'PASS %s\n' "demmsoo add --help documents every form"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo add --help documents every form" "$(cat "$TMP_DIR/add_help")"
    failures=$((failures + 1))
fi

run_case "demmsoo run requires --image before --" \
    'demmsoo: demmsoo run requires --image.' \
    demmsoo run -- sh -c "echo hi"

run_case "demmsoo run --image (occasional command)" \
    "$base alpine:3.20 sh -c echo hi" \
    demmsoo run --image alpine:3.20 -- sh -c "echo hi"

run_case "unknown tool is rejected" \
    "demmsoo: unsupported shim command: rustc" \
    rustc --version

# --- Project configuration, trust, lockfile ------------------------------------

PROJ_DIR="$TMP_DIR/proj"
mkdir -p "$PROJ_DIR"

proj_prefix="docker run --rm -i -u $uid:$gid"

cat >"$PROJ_DIR/.demmsoo.sh" <<'EOF'
demmsoo_override_python() {
    TOOL_IMAGE='python:3.11-alpine'
}
demmsoo_override_jq() {
    TOOL_IMAGE='ghcr.io/jqlang/jq:1.9'
}
demmsoo_tool_helm() {
    TOOL_NAME='helm'
    TOOL_IMAGE='alpine/helm:3.14'
    TOOL_COMMANDS=(helm)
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
}
demmsoo_register_tool helm
EOF

untrusted_warning="demmsoo: ignoring untrusted project config $PROJ_DIR/.demmsoo.sh. Approve it with \"demmsoo allow\"."

run_case_in "$PROJ_DIR" "untrusted project config is ignored with a warning" \
    "$untrusted_warning
$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python --version" \
    python --version

printf 'y\n' | (cd "$PROJ_DIR" && "$DISPATCHER" demmsoo allow) >/dev/null

run_case_in "$PROJ_DIR" "trusted project config overrides image" \
    "$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.11-alpine python --version" \
    python --version

mkdir -p "$FAKE_HOME/.config/demmsoo"
cat >"$FAKE_HOME/.config/demmsoo/config.sh" <<'EOF'
demmsoo_override_jq() {
    TOOL_IMAGE='ghcr.io/jqlang/jq:1.8'
}
EOF

run_case "global config override applies" \
    "$base ghcr.io/jqlang/jq:1.8 --version" \
    jq --version

run_case_in "$PROJ_DIR" "project config wins over global config" \
    "$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -e SHELL=/bin/sh -e HOME=/tmp ghcr.io/jqlang/jq:1.9 --version" \
    jq --version

# --- Project manifest (.demmsoo.ini): declarative data, no trust needed -------

MANIF_DIR="$TMP_DIR/manif"
mkdir -p "$MANIF_DIR"
cat >"$MANIF_DIR/.demmsoo.ini" <<EOF
# demmsoo manifest: data, parsed never executed
[python]
; 'flag' style comments are supported too
image = python:3.10-alpine

[jq]
image = ghcr.io/jqlang/jq:1.9 ; inline comment

[php]
image = php:8.3-alpine
env[] = FOO=bar
mounts[] = $MANIF_DIR/shared:/shared:ro
EOF

MANIF_PREFIX="docker run --rm -i -u $uid:$gid"

run_case_in "$MANIF_DIR" "manifest overrides the registry image" \
    "$MANIF_PREFIX -v $MANIF_DIR:$MANIF_DIR -w $MANIF_DIR -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.10-alpine python --version" \
    python --version

# The global config override (demmsoo_override_jq) is applied after the
# manifest section: executable overrides win over declarative data even
# when the code lives in the user-level config.
run_case_in "$MANIF_DIR" "global config override beats the manifest" \
    "$MANIF_PREFIX -v $MANIF_DIR:$MANIF_DIR -w $MANIF_DIR -e SHELL=/bin/sh -e HOME=/tmp ghcr.io/jqlang/jq:1.8 --version" \
    jq --version

run_case_in "$MANIF_DIR" "manifest adds lists and a project-local mount" \
    "$MANIF_PREFIX -v $MANIF_DIR:$MANIF_DIR -w $MANIF_DIR -v $MANIF_DIR/shared:/shared:ro -e SHELL=/bin/sh -e HOME=/tmp -e FOO=bar php:8.3-alpine php --version" \
    php --version

# A data file must not mount a host path outside the project directory.
mkdir -p "$TMP_DIR/bad-mount"
printf '[php]\nmounts[] = /etc:/etc\n' >"$TMP_DIR/bad-mount/.demmsoo.ini"
run_case_in "$TMP_DIR/bad-mount" "manifest rejects a mount outside the project" \
    "demmsoo: mount '/etc:/etc' in [php] is outside the project directory." \
    php --version

mkdir -p "$TMP_DIR/bad-mount-lock"
printf '[php]\nmounts[] = /etc:/etc\n' >"$TMP_DIR/bad-mount-lock/.demmsoo.lock"
run_case_in "$TMP_DIR/bad-mount-lock" "lockfile rejects a mount outside the project" \
    "demmsoo: mount '/etc:/etc' in [php] is outside the project directory." \
    php --version

run_case_in "$MANIF_DIR" "demmsoo config reports the manifest" \
    "global config:    $FAKE_HOME/.config/demmsoo/config.sh (present)
manifest:         $MANIF_DIR/.demmsoo.ini
project config:   none (searched from $MANIF_DIR upward)
lockfile:         none
resolved image:   python:3.10-alpine
resolved command: python" \
    demmsoo config python

BAD_MANIF="$TMP_DIR/bad-manif"
mkdir -p "$BAD_MANIF"
printf '[python]\nimage = x -y\n' >"$BAD_MANIF/.demmsoo.ini"
run_case_in "$BAD_MANIF" "manifest rejects an invalid image" \
    "demmsoo: invalid image 'x -y' in [python]." \
    python --version

printf '[python]\nimagee = python:3.10-alpine\n' >"$BAD_MANIF/.demmsoo.ini"
run_case_in "$BAD_MANIF" "manifest rejects an unknown key" \
    "demmsoo: unknown key 'imagee' in [python] (declarative files support: image, container_command, commands, entrypoint, user, env, mounts, cache_name, cache_mount, cache_env, server_trigger, server_engine, server_adapters)." \
    python --version

mkdir -p "$TMP_DIR/bad-manif-2"
printf 'image = python:3.10-alpine\n' >"$TMP_DIR/bad-manif-2/.demmsoo.ini"
run_case_in "$TMP_DIR/bad-manif-2" "manifest rejects a key outside a section" \
    "demmsoo: key outside a section in $TMP_DIR/bad-manif-2/.demmsoo.ini: image = python:3.10-alpine" \
    demmsoo config

mkdir -p "$TMP_DIR/bad-manif-3"
printf '[python]\nthis line has no equals sign\n' >"$TMP_DIR/bad-manif-3/.demmsoo.ini"
run_case_in "$TMP_DIR/bad-manif-3" "manifest rejects a malformed line" \
    "demmsoo: invalid line in $TMP_DIR/bad-manif-3/.demmsoo.ini (expected 'key = value'): this line has no equals sign" \
    demmsoo config

mkdir -p "$TMP_DIR/bad-manif-4"
printf '[python]\nserver_engine = listen\n' >"$TMP_DIR/bad-manif-4/.demmsoo.ini"
run_case_in "$TMP_DIR/bad-manif-4" "manifest rejects an invalid server_engine" \
    "demmsoo: invalid server_engine 'listen' for python (expected endpoint)." \
    python --version

mkdir -p "$TMP_DIR/bad-manif-5"
printf '[python]\ncache_name = ../../etc\n' >"$TMP_DIR/bad-manif-5/.demmsoo.ini"
run_case_in "$TMP_DIR/bad-manif-5" "manifest rejects a cache_name with path traversal" \
    "demmsoo: invalid cache_name '../../etc' in [python]." \
    python --version

# The lockfile applies on its own: a project may ship only generated data.
LOCK_ONLY="$TMP_DIR/lock-only"
mkdir -p "$LOCK_ONLY"
printf '[python]\nimage = sha256:fakeimageid\n' >"$LOCK_ONLY/.demmsoo.lock"

run_case_in "$LOCK_ONLY" "lockfile applies without any project config" \
    "$proj_prefix -v $LOCK_ONLY:$LOCK_ONLY -w $LOCK_ONLY -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache sha256:fakeimageid python --version" \
    python --version

# The lockfile parse must not erase the manifest sections: the manifest
# fields (env, mounts, ...) keep applying together with the locked image.
MANIF_LOCK="$TMP_DIR/manif-lock"
mkdir -p "$MANIF_LOCK"
printf '[python]\nenv[] = FOO=bar\n' >"$MANIF_LOCK/.demmsoo.ini"
printf '[python]\nimage = sha256:fakeimageid\n' >"$MANIF_LOCK/.demmsoo.lock"

run_case_in "$MANIF_LOCK" "manifest fields survive the lockfile parse" \
    "$proj_prefix -v $MANIF_LOCK:$MANIF_LOCK -w $MANIF_LOCK -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e FOO=bar -e PIP_CACHE_DIR=/tmp/pip-cache sha256:fakeimageid python --version" \
    python --version

(cd "$PROJ_DIR" && "$DISPATCHER" demmsoo lock python) >/dev/null

run_case_in "$PROJ_DIR" "lockfile wins over project config" \
    "$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache sha256:fakeimageid python --version" \
    python --version

"$DISPATCHER" demmsoo deny "$PROJ_DIR" >/dev/null

# The lockfile is data: deny revokes the trust of .demmsoo.sh only, the pin
# keeps applying.
run_case_in "$PROJ_DIR" "deny revokes trust but the lockfile pin keeps applying" \
    "$untrusted_warning
$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache sha256:fakeimageid python --version" \
    python --version

printf 'y\n' | (cd "$PROJ_DIR" && "$DISPATCHER" demmsoo allow) >/dev/null

run_case_in "$PROJ_DIR" "extra project tool runs" \
    "$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -e SHELL=/bin/sh -e HOME=/tmp alpine/helm:3.14 version" \
    helm version

list_output="$(cd "$PROJ_DIR" && "$DISPATCHER" demmsoo list --all </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_output == *'helm '* ]] && [[ $list_output == *' (project)'* ]]; then
    printf 'PASS %s\n' "demmsoo list --all marks the project tool"
else
    printf 'FAIL %s\n  expected output containing: helm ... (project)\n  actual:   %s\n' "demmsoo list marks the project tool" "$list_output"
    failures=$((failures + 1))
fi

(cd "$PROJ_DIR" && "$DISPATCHER" demmsoo add helm) >/dev/null

run_shim_case "$FAKE_HOME/.local/bin/helm" "$PROJ_DIR" "added shim runs the project tool" \
    "$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -e SHELL=/bin/sh -e HOME=/tmp alpine/helm:3.14 version" \
    version

# --- demmsoo add NAME:IMAGE_TAG (custom tools) ---------------------------------

run_case "unknown tool without image hint" \
    "demmsoo: unknown tool: helmctl. Available tools: composer jq node npm npx php python. For a tool that is not registered use: demmsoo add helmctl:IMAGE_TAG." \
    demmsoo add helmctl

# The namespace is dropped: the command is the last image segment.
(cd "$WORK_DIR" && "$DISPATCHER" demmsoo add team/helmctl:1.2.3) >/dev/null

run_case_in "$WORK_DIR" "custom tool runs from the short form" \
    "$base team/helmctl:1.2.3 --version" \
    helmctl --version

total=$((total + 1))
if [[ -f "$FAKE_HOME/.config/demmsoo/custom-tools.ini" ]] && grep -Fq '[helmctl]' "$FAKE_HOME/.config/demmsoo/custom-tools.ini" && grep -Fq 'image = team/helmctl:1.2.3' "$FAKE_HOME/.config/demmsoo/custom-tools.ini"; then
    printf 'PASS %s\n' "custom tool definition is saved as data"
else
    printf 'FAIL %s\n' "custom tool definition is saved as data"
    failures=$((failures + 1))
fi

total=$((total + 1))
if [[ -x "$FAKE_HOME/.local/bin/helmctl" ]] && grep -Fq '.demmsoo-dispatcher' "$FAKE_HOME/.local/bin/helmctl"; then
    printf 'PASS %s\n' "custom tool shim is installed"
else
    printf 'FAIL %s\n' "custom tool shim is installed"
    failures=$((failures + 1))
fi

list_output="$("$DISPATCHER" demmsoo list </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_output == *'team/helmctl:1.2.3'* ]]; then
    printf 'PASS %s\n' "demmsoo list shows the custom tool"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo list shows the custom tool" "$list_output"
    failures=$((failures + 1))
fi

# demmsoo list shows only the installed shims; --all shows the whole registry.
list_output="$("$DISPATCHER" demmsoo list </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_output != *'php '* ]]; then
    printf 'PASS %s\n' "demmsoo list hides tools that are not installed"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo list hides tools that are not installed" "$list_output"
    failures=$((failures + 1))
fi

list_output="$("$DISPATCHER" demmsoo list --all </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_output == *'php '* ]]; then
    printf 'PASS %s\n' "demmsoo list --all shows tools that are not installed"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo list --all shows tools that are not installed" "$list_output"
    failures=$((failures + 1))
fi

run_case_in "$WORK_DIR" "demmsoo config resolves the custom tool" \
    "global config:    $FAKE_HOME/.config/demmsoo/config.sh (present)
manifest:         none (searched from $WORK_DIR upward)
project config:   none (searched from $WORK_DIR upward)
lockfile:         none
resolved image:   team/helmctl:1.2.3
resolved command: (verbatim command args)" \
    demmsoo config helmctl

# A digest in the short form is rejected before anything is written.
run_case "digest in the short form is rejected" \
    'demmsoo: demmsoo add: digests are not supported in the short form: jq@sha256:abc. Use: demmsoo add NAME --image IMAGE.' \
    demmsoo add jq@sha256:abc

# --- demmsoo add NAME --image (pin an existing tool) ----------------------------

"$DISPATCHER" demmsoo add python --image python:3.11-alpine >/dev/null

run_case "explicit --image pins an existing tool" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.11-alpine python --version" \
    python --version

total=$((total + 1))
if grep -Fq '[python]' "$FAKE_HOME/.config/demmsoo/custom-tools.ini" && grep -Fq 'image = python:3.11-alpine' "$FAKE_HOME/.config/demmsoo/custom-tools.ini"; then
    printf 'PASS %s\n' "pinned tool is saved in the custom tools file"
else
    printf 'FAIL %s\n' "pinned tool is saved in the custom tools file"
    failures=$((failures + 1))
fi

run_case "python3 keeps serving the pinned tool" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.11-alpine python -c print(7)" \
    python3 -c "print(7)"

# A pin stores only the image: the base definition (hooks, adapters, cache)
# stays in the registry and keeps working after the pin.
run_case "pinned python keeps the http.server adapter" \
    "demmsoo: serving on http://127.0.0.1:8123
$prefix -p 127.0.0.1:8123:8123 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.11-alpine python -m http.server 8123" \
    python -m http.server 8123

"$DISPATCHER" demmsoo add node --image node:20-alpine >/dev/null

run_case "pinned node keeps the vite adapter" \
    "demmsoo: serving on http://127.0.0.1:5173
$prefix -p 127.0.0.1:5173:5173 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp node:20-alpine node vite dev --host 0.0.0.0 --port 5173" \
    node vite dev

total=$((total + 1))
if grep -Fq '[node]' "$FAKE_HOME/.config/demmsoo/custom-tools.ini" &&
    ! grep -Fq 'server_adapters' "$FAKE_HOME/.config/demmsoo/custom-tools.ini"; then
    printf 'PASS %s\n' "a pin stores only the image"
else
    printf 'FAIL %s\n' "a pin stores only the image"
    failures=$((failures + 1))
fi

"$DISPATCHER" demmsoo remove node >/dev/null

# The saved pin is data: without the pin overriden by a project manifest,
# every project uses it.
run_case "pin persists across invocations" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.11-alpine python --version" \
    python --version

# The custom file keep the untouched helmctl section intact after the pin
# of python (rewriting preserves the other sections).
total=$((total + 1))
if grep -Fq '[helmctl]' "$FAKE_HOME/.config/demmsoo/custom-tools.ini" && grep -Fq 'image = team/helmctl:1.2.3' "$FAKE_HOME/.config/demmsoo/custom-tools.ini"; then
    printf 'PASS %s\n' "custom tools file keeps untouched sections"
else
    printf 'FAIL %s\n' "custom tools file keeps untouched sections"
    failures=$((failures + 1))
fi

# Last pin wins: pinning again replaces the section, not duplicates it.
"$DISPATCHER" demmsoo add python --image python:3.12-alpine >/dev/null

run_case "re-pinning replaces the section" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python --version" \
    python --version

total=$((total + 1))
if [[ $(grep -cF '[python]' "$FAKE_HOME/.config/demmsoo/custom-tools.ini") -eq 1 ]]; then
    printf 'PASS %s\n' "re-pinning does not duplicate the section"
else
    printf 'FAIL %s\n' "re-pinning does not duplicate the section"
    failures=$((failures + 1))
fi

"$DISPATCHER" cat >/dev/null 2>&1 || true
rm -f "$FAKE_HOME/.config/demmsoo/custom-tools.ini"

# --- demmsoo remove of a custom tool ---------------------------------------

(cd "$WORK_DIR" && "$DISPATCHER" demmsoo add team/helmctl:1.2.3) >/dev/null

run_case "remove dry run covers a custom tool" \
    "Removing: helmctl
-------------------------------
  remove: $FAKE_HOME/.local/bin/helmctl
  remove: definition of helmctl (.config/demmsoo/custom-tools.ini)
  remove: team/helmctl:1.2.3
-------------------------------
Dry run: nothing was removed." \
    demmsoo remove helmctl --dry-run

"$DISPATCHER" demmsoo remove helmctl >/dev/null

total=$((total + 1))
if [[ ! -e "$FAKE_HOME/.local/bin/helmctl" ]]; then
    printf 'PASS %s\n' "remove removes the custom tool shim"
else
    printf 'FAIL %s\n' "remove removes the custom tool shim"
    failures=$((failures + 1))
fi

# The definition is forgotten too: a removed custom tool must not stay
# registered (and listed) after its shim is gone.
total=$((total + 1))
if [[ ! -f $FAKE_HOME/.config/demmsoo/custom-tools.ini ]] ||
    ! grep -Fq '[helmctl]' "$FAKE_HOME/.config/demmsoo/custom-tools.ini"; then
    printf 'PASS %s\n' "remove forgets the custom tool definition"
else
    printf 'FAIL %s\n' "remove forgets the custom tool definition"
    failures=$((failures + 1))
fi

list_output="$("$DISPATCHER" demmsoo list --all </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_output != *'helmctl'* ]]; then
    printf 'PASS %s\n' "a removed custom tool is no longer listed"
else
    printf 'FAIL %s\n  actual:   %s\n' "a removed custom tool is no longer listed" "$list_output"
    failures=$((failures + 1))
fi

run_case_in "$PROJ_DIR" "demmsoo config without command" \
    "global config:    $FAKE_HOME/.config/demmsoo/config.sh (present)
manifest:         none (searched from $PROJ_DIR upward)
project config:   $PROJ_DIR/.demmsoo.sh (trusted)
lockfile:         $PROJ_DIR/.demmsoo.lock" \
    demmsoo config

run_case_in "$PROJ_DIR" "demmsoo config shows resolution" \
    "global config:    $FAKE_HOME/.config/demmsoo/config.sh (present)
manifest:         none (searched from $PROJ_DIR upward)
project config:   $PROJ_DIR/.demmsoo.sh (trusted)
lockfile:         $PROJ_DIR/.demmsoo.lock
resolved image:   sha256:fakeimageid
resolved command: python" \
    demmsoo config python

# --- TOOL_RUN: derived image customization -----------------------------------

cat >>"$FAKE_HOME/.config/demmsoo/config.sh" <<'EOF'

demmsoo_override_jq() {
    TOOL_RUN=('apk add --no-cache curl')
}
EOF

# The later override replaces the earlier one, so the base image is the
# registry default again (ghcr.io/jqlang/jq:1.7.1).
jq_base='ghcr.io/jqlang/jq:1.7.1'
jq_run='apk add --no-cache curl'
jq_hash="$(printf '%s\n%s' "$jq_base" "$jq_run" | sha256sum | cut -c1-12)"
jq_derived="demmsoo/jq:$jq_hash"

run_case "TOOL_RUN builds and uses a derived image on first use" \
    "demmsoo: building custom image $jq_derived (base: $jq_base)...
$base $jq_derived --version" \
    jq --version

total=$((total + 1))
if [[ -f "$TMP_DIR/built-${jq_derived//\//_}" ]]; then
    printf 'PASS %s\n' "TOOL_RUN build was invoked with the derived tag"
else
    printf 'FAIL %s\n' "TOOL_RUN build was invoked with the derived tag"
    failures=$((failures + 1))
fi

run_case "TOOL_RUN derived image is reused once built" \
    "$base $jq_derived --version" \
    jq --version

run_case_in "$WORK_DIR" "demmsoo config shows the derived image and run lines" \
    "global config:    $FAKE_HOME/.config/demmsoo/config.sh (present)
manifest:         none (searched from $WORK_DIR upward)
project config:   none (searched from $WORK_DIR upward)
lockfile:         none
resolved image:   $jq_base
derived image:    $jq_derived
custom run:       $jq_run
resolved command: (verbatim command args)" \
    demmsoo config jq

# --- Node dev-server adapters (hooks + adapter engine) -----------------------

# The vite hooks normalize the endpoint host and publish the container port.
run_case "node vite dev gets default host and port" \
    "demmsoo: serving on http://127.0.0.1:5173
docker run --rm -i -u $uid:$gid -p 127.0.0.1:5173:5173 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp node:22-alpine node vite dev --host 0.0.0.0 --port 5173" \
    node vite dev

# vite build is not a server: no adapter, no publish, no flags.
run_case "node vite build is left untouched" \
    "docker run --rm -i -u $uid:$gid -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp node:22-alpine node vite build" \
    node vite build

run_case "npx hooks detect the adapter as well" \
    "demmsoo: serving on http://127.0.0.1:5173
docker run --rm -i -u $uid:$gid -p 127.0.0.1:5173:5173 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npx vite dev --host 0.0.0.0 --port 5173" \
    npx vite dev

run_case "next adapter normalizes short hostname and port flags" \
    "demmsoo: serving on http://127.0.0.1:3900
docker run --rm -i -u $uid:$gid -p 127.0.0.1:3900:3900 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp node:22-alpine node next start -H 0.0.0.0 -p 3900" \
    node next start -H localhost -p 3900

run_case "vite host is normalized, explicit port is kept" \
    "demmsoo: serving on http://127.0.0.1:5173
docker run --rm -i -u $uid:$gid -p 127.0.0.1:5173:5173 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp node:22-alpine node vite dev --host 0.0.0.0 --port 5173" \
    node vite dev --host localhost --port 5173

run_case "vite host accepts the host=PORT flag form" \
    "demmsoo: serving on http://127.0.0.1:5173
docker run --rm -i -u $uid:$gid -p 127.0.0.1:5173:5173 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp node:22-alpine node vite dev --host 0.0.0.0 --port=5173" \
    node vite dev --host 127.0.0.1 --port=5173

# The wrapper publish suppresses the adapter default publish.
run_case "--demmsoo-port suppresses the adapter default publish" \
    "demmsoo: serving on http://127.0.0.1:9000
docker run --rm -i -u $uid:$gid -p 127.0.0.1:9000:9000 -v $workdir:$workdir -w $workdir -e SHELL=/bin/sh -e HOME=/tmp node:22-alpine node vite dev --host 0.0.0.0 --port 5173" \
    node --demmsoo-port 9000 vite dev

run_case "react-scripts adapter sets HOST and PORT environment" \
    "demmsoo: serving on http://127.0.0.1:3000
docker run --rm -i -u $uid:$gid -p 127.0.0.1:3000:3000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache -e HOST=0.0.0.0 -e PORT=3000 node:22-alpine npx react-scripts start --host 0.0.0.0 --port 3000" \
    npx react-scripts start

# The serve adapter uses the listen option instead of separate flags.
# serve requires the tcp:// scheme: a bare host:port is rejected as an
# unknown URL protocol.
run_case "serve adapter normalizes the listen endpoint" \
    "demmsoo: serving on http://127.0.0.1:9000
docker run --rm -i -u $uid:$gid -p 127.0.0.1:9000:9000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npx serve --listen tcp://0.0.0.0:9000 --no-clipboard" \
    npx serve --listen 9000

run_case "serve adapter appends the default listen option" \
    "demmsoo: serving on http://127.0.0.1:3000
docker run --rm -i -u $uid:$gid -p 127.0.0.1:3000:3000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npx serve --listen tcp://0.0.0.0:3000 --no-clipboard" \
    npx serve

# The container has no clipboard: the adapter disables the copy, but an
# explicit --no-clipboard from the user is not duplicated.
run_case "serve adapter keeps an explicit --no-clipboard" \
    "demmsoo: serving on http://127.0.0.1:3000
docker run --rm -i -u $uid:$gid -p 127.0.0.1:3000:3000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npx serve --no-clipboard --listen tcp://0.0.0.0:3000" \
    npx serve --no-clipboard

# Without a package.json the npm script adapter is not engaged.
run_case "npm run without a package.json is left untouched" \
    "docker run --rm -i -u $uid:$gid -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npm run dev" \
    npm run dev

# With a package.json the npm script is read through the container and its
# content feeds the adapter detection.
NPM_DIR="$TMP_DIR/npm-proj"
mkdir -p "$NPM_DIR"
printf '{"scripts":{"dev":"vite dev"}}\n' >"$NPM_DIR/package.json"
printf 'vite dev\n' >"$TMP_DIR/npm_script.txt"

run_case_in "$NPM_DIR" "npm run dev applies the script adapter" \
    "demmsoo: serving on http://127.0.0.1:5173
docker run --rm -i -u $uid:$gid -p 127.0.0.1:5173:5173 -v $NPM_DIR:$NPM_DIR -w $NPM_DIR -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npm run dev -- --host 0.0.0.0 --port 5173" \
    npm run dev

run_case "npm run without a script name is left untouched" \
    "docker run --rm -i -u $uid:$gid -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/node:/tmp/npm-cache -e SHELL=/bin/sh -e HOME=/tmp -e npm_config_cache=/tmp/npm-cache node:22-alpine npm run" \
    npm run

rm -f "$TMP_DIR/npm_script.txt"

# --- Python http.server adapter ----------------------------------------------

run_case "python -m http.server publishes the default port" \
    "demmsoo: serving on http://127.0.0.1:8000
$prefix -p 127.0.0.1:8000:8000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server" \
    python -m http.server

run_case "python -m http.server with --bind uses the default port" \
    "demmsoo: serving on http://127.0.0.1:8000
$prefix -p 127.0.0.1:8000:8000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server --bind 0.0.0.0" \
    python -m http.server --bind 127.0.0.1

run_case "python -m http.server uses the positional port" \
    "demmsoo: serving on http://127.0.0.1:8123
$prefix -p 127.0.0.1:8123:8123 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server 8123" \
    python -m http.server 8123

run_case "python -m http.server normalizes the bind address" \
    "demmsoo: serving on http://127.0.0.1:8123
$prefix -p 127.0.0.1:8123:8123 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server 8123 --bind 0.0.0.0" \
    python -m http.server 8123 --bind 127.0.0.1

run_case "python -m http.server normalizes --bind=VALUE" \
    "demmsoo: serving on http://127.0.0.1:8123
$prefix -p 127.0.0.1:8123:8123 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server --bind=0.0.0.0 8123" \
    python -m http.server --bind=127.0.0.1 8123

run_case "python -m http.server normalizes -bVALUE" \
    "demmsoo: serving on http://127.0.0.1:8123
$prefix -p 127.0.0.1:8123:8123 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server -b0.0.0.0 8123" \
    python -m http.server -b127.0.0.1 8123

run_case "python3 -m http.server is detected as well" \
    "demmsoo: serving on http://127.0.0.1:9000
$prefix -p 127.0.0.1:9000:9000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server --bind 0.0.0.0 9000" \
    python3 -m http.server --bind localhost 9000

run_case "python -mhttp.server attached form is detected" \
    "demmsoo: serving on http://127.0.0.1:8000
$prefix -p 127.0.0.1:8000:8000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -mhttp.server" \
    python -mhttp.server

run_case "python -m http.server skips option values when reading the port" \
    "demmsoo: serving on http://127.0.0.1:8123
$prefix -p 127.0.0.1:8123:8123 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server --directory /tmp -p HTTP/1.1 8123" \
    python -m http.server --directory /tmp -p HTTP/1.1 8123

run_case "python -m http.server respects --demmsoo-port" \
    "demmsoo: serving on http://127.0.0.1:9000
$prefix -p 127.0.0.1:9000:9000 -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m http.server 8123" \
    python --demmsoo-port 9000 -m http.server 8123

run_case "python -m json.tool is not a server" \
    "$prefix -v $workdir:$workdir -w $workdir -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache python:3.12-alpine python -m json.tool" \
    python -m json.tool

# --- Tool hooks --------------------------------------------------------------

HOOK_DIR="$TMP_DIR/hook-proj"
mkdir -p "$HOOK_DIR"
cat >"$HOOK_DIR/.demmsoo.ini" <<'EOF'
[project]
tools = mariadb
EOF

cat >"$HOOK_DIR/.demmsoo.sh" <<'EOF'
demmsoo_tool_hooked() {
    TOOL_NAME='hooked'
    TOOL_IMAGE='alpine:3.20'
    TOOL_COMMANDS=(hooked)
    TOOL_CONTAINER_COMMAND=''
    TOOL_HOOKS=(hooked=demmsoo_hook_missing)
}
demmsoo_register_tool hooked

demmsoo_tool_mariadb() {
    TOOL_NAME='mariadb'
    TOOL_IMAGE='alpine/mariadb:10.6'
    TOOL_COMMANDS=(mariadb)
    TOOL_CONTAINER_COMMAND=''
}
demmsoo_register_tool mariadb
EOF

printf 'y\n' | (cd "$HOOK_DIR" && "$DISPATCHER" demmsoo allow) >/dev/null

run_case_in "$HOOK_DIR" "hook referencing a missing function is an error" \
    'demmsoo: tool hook not found: demmsoo_hook_missing' \
    hooked --version

list_output="$(cd "$HOOK_DIR" && "$DISPATCHER" demmsoo list --all </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_output == *'mariadb '* ]] && [[ $list_output == *' (project)'* ]]; then
    printf 'PASS %s\n' "manifest [project] tools registration shows in the list"
else
    printf 'FAIL %s\n' "manifest [project] tools registration shows in the list"
    failures=$((failures + 1))
fi

# --- demmsoo search -----------------------------------------------------------

run_case "demmsoo search requires a term" \
    'demmsoo: demmsoo search requires a search term.' \
    demmsoo search

run_case "demmsoo search sorts official first then stars desc" \
    '┌────────────────────────────────────┬───────┬──────────────────────────┬──────────────────────────┐
│ NAME                               │ STARS │ DESCRIPTION              │ URL                      │
├────────────────────────────────────┼───────┼──────────────────────────┼──────────────────────────┤
│ library/official-tool [official]   │   150 │ Official tool with stars │ hub.docker.com/_/        │
│                                    │       │                          │ official-tool            │
│ library/official-tool-2 [official] │    50 │ Official tool with fewer │ hub.docker.com/_/        │
│                                    │       │ stars                    │ official-tool-2          │
│ community/star-tool                │   500 │ Community tool with many │ hub.docker.com/r/        │
│                                    │       │ stars                    │ community/star-tool      │
│ community/cool-tool                │    10 │ Community maintained     │ hub.docker.com/r/        │
│                                    │       │ tool                     │ community/cool-tool      │
└────────────────────────────────────┴───────┴──────────────────────────┴──────────────────────────┘' \
    demmsoo search php

# --- demmsoo remove -----------------------------------------------------------

run_case "demmsoo remove requires a tool or --all" \
    'demmsoo: demmsoo remove requires at least one tool name (or --all).' \
    demmsoo remove

run_case "demmsoo remove rejects unknown tools" \
    'demmsoo: unknown tool: unknowntool. Available tools: composer jq node npm npx php python.' \
    demmsoo remove unknowntool

# Remove php: install a shim and simulate an existing derived image.
"$DISPATCHER" demmsoo add php >/dev/null
touch "$TMP_DIR/derived-demmsoo_php"

run_case "remove dry run lists shim, derived image and base image" \
    "Removing: php
-------------------------------
  remove: $FAKE_HOME/.local/bin/php
  remove: demmsoo/php:deadbeef1234
  remove: php:8.4-alpine
-------------------------------
Dry run: nothing was removed." \
    demmsoo remove php --dry-run

total=$((total + 1))
if [[ -e "$FAKE_HOME/.local/bin/php" ]]; then
    printf 'PASS remove dry run keeps the shim\n'
else
    printf 'FAIL remove dry run keeps the shim\n'
    failures=$((failures + 1))
fi

# Remove npm: the node cache bucket and node:22-alpine stay (node remains).
"$DISPATCHER" demmsoo add npm >/dev/null

run_case "remove keeps resources shared with remaining tools" \
    "Removing: npm
-------------------------------
  remove: $FAKE_HOME/.local/bin/npm
-------------------------------
Dry run: nothing was removed." \
    demmsoo remove npm --dry-run

run_case "remove removes the tool shim, derived image and base image" \
    "Removing: php
-------------------------------
  remove: $FAKE_HOME/.local/bin/php
  remove: demmsoo/php:deadbeef1234
  remove: php:8.4-alpine
-------------------------------
Remove complete.
Project files (.demmsoo.ini, .demmsoo.sh, .demmsoo.lock) were left untouched." \
    demmsoo remove php

total=$((total + 1))
if [[ ! -e "$FAKE_HOME/.local/bin/php" ]]; then
    printf 'PASS remove removes the tool shim\n'
else
    printf 'FAIL remove removes the tool shim\n'
    failures=$((failures + 1))
fi

# A non-demmsoo file at a shim path is never removed.
printf '#!/bin/sh\necho my-own-php\n' >"$FAKE_HOME/.local/bin/php"
chmod 755 "$FAKE_HOME/.local/bin/php"

run_case "remove refuses to remove files that are not demmsoo shims" \
    "Removing: php
-------------------------------
  remove: demmsoo/php:deadbeef1234
  remove: php:8.4-alpine
  note:   shim: $FAKE_HOME/.local/bin/php is not a demmsoo shim; skipped.
-------------------------------
Dry run: nothing was removed." \
    demmsoo remove php --dry-run

rm -f "$FAKE_HOME/.local/bin/php"

# Remove --all removes every registry tool shim but keeps the demmsoo core.
"$DISPATCHER" demmsoo add jq python >/dev/null
"$DISPATCHER" demmsoo remove --all >/dev/null

total=$((total + 1))
if [[ ! -e "$FAKE_HOME/.local/bin/jq" && ! -e "$FAKE_HOME/.local/bin/python" &&
    ! -e "$FAKE_HOME/.local/bin/npm" &&
    -e "$FAKE_HOME/.local/bin/.demmsoo-dispatcher" &&
    -e "$FAKE_HOME/.local/bin/.demmsoo-tools.sh" &&
    -e "$FAKE_HOME/.local/bin/helm" ]]; then
    printf 'PASS remove --all removes tool shims and keeps the demmsoo core\n'
else
    printf 'FAIL remove --all removes tool shims and keeps the demmsoo core\n'
    failures=$((failures + 1))
fi

# --- Summary ----------------------------------------------------------------

printf '\n%s test cases, %s failures\n' "$total" "$failures"
if [[ $failures -gt 0 ]]; then
    exit 1
fi
