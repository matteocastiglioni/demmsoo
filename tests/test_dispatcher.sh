#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni

# Automated tests for the demmsoo dispatcher and tool registry.
#
# Strategy:
#   A fake `docker` binary records the exact arguments the dispatcher
#   assembles, so pass-through semantics (empty TOOL_CONTAINER_COMMAND) are
#   verifiable without running containers or requiring Docker.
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
cp "$REPO_DIR/skills/demmsoo/SKILL.md" "$FAKE_HOME/.local/bin/.demmsoo-skill.md"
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

run_case "demmsoo help prints the main help" \
    "$(cat "$TMP_DIR/main_help")" \
    demmsoo help

run_case "bare demmsoo prints the main help" \
    "$(cat "$TMP_DIR/main_help")" \
    demmsoo

"$DISPATCHER" demmsoo list --help >"$TMP_DIR/list_help" 2>&1 || true
run_case "demmsoo help SUBCOMMAND prints the subcommand help" \
    "$(cat "$TMP_DIR/list_help")" \
    demmsoo help list

run_case "demmsoo --version prints the version" \
    'demmsoo dev' \
    demmsoo --version

# --- demmsoo skill ------------------------------------------------------------

SKILLS_DIR="$TMP_DIR/skills"
run_case "demmsoo skill install copies the embedded skill" \
    "demmsoo: skill installed: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill install --dir "$SKILLS_DIR"

total=$((total + 1))
if cmp -s "$REPO_DIR/skills/demmsoo/SKILL.md" "$SKILLS_DIR/demmsoo/SKILL.md"; then
    printf 'PASS %s\n' "demmsoo skill install writes the exact skill file"
else
    printf 'FAIL %s\n' "demmsoo skill install writes the exact skill file"
    failures=$((failures + 1))
fi

run_case "demmsoo skill install is idempotent" \
    "demmsoo: skill already up to date: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill install --dir "$SKILLS_DIR"

run_case "demmsoo skill status reports an up-to-date skill" \
    "demmsoo: skill installed and up to date: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill status --dir "$SKILLS_DIR"

run_case "demmsoo skill status --json emits a stable document" \
    "{\"schema\":\"demmsoo.skill.v1\",\"path\":\"$SKILLS_DIR/demmsoo/SKILL.md\",\"installed\":true,\"current\":true}" \
    demmsoo skill status --dir "$SKILLS_DIR" --json

printf 'modified\n' >>"$SKILLS_DIR/demmsoo/SKILL.md"
run_case "demmsoo skill status reports an outdated skill" \
    "demmsoo: skill installed but outdated: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill status --dir "$SKILLS_DIR"

run_case "demmsoo skill remove refuses a modified skill" \
    "demmsoo: refusing to remove a modified skill: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill remove --dir "$SKILLS_DIR"

run_case "demmsoo skill install restores a modified skill" \
    "demmsoo: skill installed: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill install --dir "$SKILLS_DIR"

run_case "demmsoo skill remove deletes the installed skill" \
    "demmsoo: skill removed: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill remove --dir "$SKILLS_DIR"

run_case "demmsoo skill status reports a missing skill" \
    "demmsoo: skill not installed: $SKILLS_DIR/demmsoo/SKILL.md" \
    demmsoo skill status --dir "$SKILLS_DIR"

run_case "demmsoo skill requires an action" \
    'demmsoo: demmsoo skill requires an action: install, status or remove.' \
    demmsoo skill

run_case "demmsoo skill rejects --user with --dir" \
    'demmsoo: use either --user or --dir, not both.' \
    demmsoo skill install --user --dir "$SKILLS_DIR"

# --- demmsoo doctor -----------------------------------------------------------

doctor_output="$(cd "$WORK_DIR" && PATH="$FAKE_HOME/.local/bin:$PATH" "$DISPATCHER" demmsoo doctor </dev/null 2>&1)"
doctor_status=$?
total=$((total + 1))
if [[ $doctor_status -eq 0 && $doctor_output == *'ok   bash'* && $doctor_output == *'ok   sha256'* && $doctor_output == *'ok   docker'* && $doctor_output == *'ok   path'* ]]; then
    printf 'PASS %s\n' "demmsoo doctor reports a healthy environment"
else
    printf 'FAIL %s\n  status:   %s\n  actual:   %s\n' "demmsoo doctor reports a healthy environment" "$doctor_status" "$doctor_output"
    failures=$((failures + 1))
fi

doctor_json="$(cd "$WORK_DIR" && PATH="$FAKE_HOME/.local/bin:$PATH" "$DISPATCHER" demmsoo doctor --json </dev/null 2>&1)"
total=$((total + 1))
if [[ $doctor_json == '{"schema":"demmsoo.doctor.v1","ok":true,"checks":['* ]] &&
    [[ $doctor_json == *'"name":"bash","status":"ok"'* ]] &&
    [[ $doctor_json == *'"name":"sha256","status":"ok"'* ]] &&
    [[ $doctor_json == *'"name":"docker-daemon","status":"ok"'* ]]; then
    printf 'PASS %s\n' "demmsoo doctor --json emits a stable document"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo doctor --json emits a stable document" "$doctor_json"
    failures=$((failures + 1))
fi

mkdir -p "$TMP_DIR/empty-home"
doctor_fail_status=0
doctor_fail_output="$(cd "$WORK_DIR" && HOME="$TMP_DIR/empty-home" PATH="$FAKE_BIN:/usr/bin:/bin" "$DISPATCHER" demmsoo doctor </dev/null 2>&1)" || doctor_fail_status=$?
total=$((total + 1))
if [[ $doctor_fail_status -ne 0 && $doctor_fail_output == *'fail path'* ]]; then
    printf 'PASS %s\n' "demmsoo doctor exits non-zero when a check fails"
else
    printf 'FAIL %s\n  status:   %s\n  actual:   %s\n' "demmsoo doctor exits non-zero when a check fails" "$doctor_fail_status" "$doctor_fail_output"
    failures=$((failures + 1))
fi

for subcommand in add list search run remove config allow deny lock doctor skill; do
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

run_case "demmsoo run --dry-run prints the shell-quoted command" \
    "'docker' 'run' '--rm' '-i' '-u' '$uid:$gid' '-v' '$workdir:$workdir' '-w' '$workdir' '-e' 'SHELL=/bin/sh' '-e' 'HOME=/tmp' 'alpine:3.20' 'sh' '-c' 'echo hi'" \
    demmsoo run --image alpine:3.20 --dry-run -- sh -c "echo hi"

run_case "demmsoo run --json prints the command as a JSON document" \
    "{\"schema\":\"demmsoo.run.v1\",\"image\":\"alpine:3.20\",\"command\":[\"docker\",\"run\",\"--rm\",\"-i\",\"-u\",\"$uid:$gid\",\"-v\",\"$workdir:$workdir\",\"-w\",\"$workdir\",\"-e\",\"SHELL=/bin/sh\",\"-e\",\"HOME=/tmp\",\"alpine:3.20\",\"sh\",\"-c\",\"echo hi\"]}" \
    demmsoo run --image alpine:3.20 --json -- sh -c "echo hi"

run_case "demmsoo run sandbox flags reach docker" \
    "'docker' 'run' '--rm' '-i' '-u' '1000:1000' '--network' 'none' '--pull' 'never' '--read-only' '-v' '$workdir:$workdir' '-w' '/tmp' '-e' 'SHELL=/bin/sh' '-e' 'HOME=/tmp' 'alpine:3.20' 'sh' '-c' 'echo hi'" \
    demmsoo run --image alpine:3.20 --network none --pull never --read-only --user 1000:1000 --workdir /tmp --dry-run -- sh -c "echo hi"

run_case "unknown tool is rejected" \
    "demmsoo: unsupported shim command: rustc" \
    rustc --version

# --- Exit codes ---------------------------------------------------------------

run_case_status() {
    local expected_status="$1" description="$2"
    shift 2
    total=$((total + 1))
    local actual_status=0
    (cd "$WORK_DIR" && "$DISPATCHER" "$@" >/dev/null 2>&1 </dev/null) || actual_status=$?
    if [[ $actual_status -eq $expected_status ]]; then
        printf 'PASS %s\n' "$description"
    else
        printf 'FAIL %s\n  expected status: %s\n  actual status:   %s\n' "$description" "$expected_status" "$actual_status"
        failures=$((failures + 1))
    fi
}

run_case_status 0 "bare demmsoo exits 0" demmsoo
run_case_status 2 "usage error exits 2 (unknown subcommand)" demmsoo nosuchcommand
run_case_status 2 "usage error exits 2 (unknown list option)" demmsoo list --nosuchoption
run_case_status 2 "usage error exits 2 (unknown tool)" rustc --version

APPROVAL_DIR="$TMP_DIR/approval-dir"
mkdir -p "$APPROVAL_DIR"
printf 'demmsoo_override_python() {\n    TOOL_IMAGE="python:3.11-alpine"\n}\n' >"$APPROVAL_DIR/.demmsoo.sh"
approval_status=0
(cd "$APPROVAL_DIR" && "$DISPATCHER" demmsoo allow </dev/null >/dev/null 2>&1) || approval_status=$?
total=$((total + 1))
if [[ $approval_status -eq 3 ]]; then
    printf 'PASS %s\n' "approval error exits 3 (allow without --yes in a pipe)"
else
    printf 'FAIL %s\n  expected status: 3\n  actual status:   %s\n' "approval error exits 3 (allow without --yes in a pipe)" "$approval_status"
    failures=$((failures + 1))
fi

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

(cd "$PROJ_DIR" && "$DISPATCHER" demmsoo allow --yes) >/dev/null

run_case_in "$PROJ_DIR" "demmsoo allow without --yes fails when stdin is not a terminal" \
    'demmsoo: demmsoo allow requires a terminal for confirmation; pass --yes to approve non-interactively.' \
    demmsoo allow

"$DISPATCHER" demmsoo deny "$PROJ_DIR" >/dev/null
run_case "demmsoo allow --yes DIR approves non-interactively" \
    "demmsoo: config trusted for $PROJ_DIR" \
    demmsoo allow --yes "$PROJ_DIR"

"$DISPATCHER" demmsoo deny "$PROJ_DIR" >/dev/null
run_case "demmsoo allow -y approves non-interactively" \
    "demmsoo: config trusted for $PROJ_DIR" \
    demmsoo allow -y "$PROJ_DIR"

"$DISPATCHER" demmsoo deny "$PROJ_DIR" >/dev/null
allow_json="$("$DISPATCHER" demmsoo allow --yes --json "$PROJ_DIR" </dev/null 2>/dev/null)" || true
total=$((total + 1))
if [[ $allow_json == '{"schema":"demmsoo.allow.v1"'* ]] &&
    [[ $allow_json == *'"trusted":true'* ]] &&
    [[ $allow_json == *"\"config\":\"$PROJ_DIR/.demmsoo.sh\""* ]]; then
    printf 'PASS %s\n' "demmsoo allow --json prints a demmsoo.allow.v1 document"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo allow --json prints a demmsoo.allow.v1 document" "$allow_json"
    failures=$((failures + 1))
fi

deny_json="$("$DISPATCHER" demmsoo deny --json "$PROJ_DIR" </dev/null 2>/dev/null)" || true
total=$((total + 1))
if [[ $deny_json == '{"schema":"demmsoo.deny.v1"'* ]] &&
    [[ $deny_json == *'"trusted":false'* ]] &&
    [[ $deny_json == *'"removed":true'* ]]; then
    printf 'PASS %s\n' "demmsoo deny --json prints a demmsoo.deny.v1 document"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo deny --json prints a demmsoo.deny.v1 document" "$deny_json"
    failures=$((failures + 1))
fi

deny_json_again="$("$DISPATCHER" demmsoo deny --json "$PROJ_DIR" </dev/null 2>/dev/null)" || true
total=$((total + 1))
if [[ $deny_json_again == *'"removed":false'* ]]; then
    printf 'PASS %s\n' "demmsoo deny --json reports removed:false when there is no trust record"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo deny --json reports removed:false when there is no trust record" "$deny_json_again"
    failures=$((failures + 1))
fi

run_case "demmsoo deny rejects an unknown option" \
    'demmsoo: unknown demmsoo deny option: --nope' \
    demmsoo deny --nope

# The deny tests above revoked the trust: restore it for the next case.
"$DISPATCHER" demmsoo allow --yes "$PROJ_DIR" >/dev/null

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

JSON_CONFIG_DIR="$TMP_DIR/json-config"
mkdir -p "$JSON_CONFIG_DIR"
run_case_in "$JSON_CONFIG_DIR" "demmsoo config --json emits a stable document" \
    "{\"schema\":\"demmsoo.config.v1\",\"global_config\":{\"path\":\"$FAKE_HOME/.config/demmsoo/config.sh\",\"present\":true},\"manifest\":{\"path\":null,\"searched_from\":\"$JSON_CONFIG_DIR\"},\"project_config\":{\"path\":null,\"trusted\":false,\"searched_from\":\"$JSON_CONFIG_DIR\"},\"lockfile\":{\"path\":null},\"command\":null}" \
    demmsoo config --json

run_case_in "$MANIF_DIR" "demmsoo config --json resolves a command" \
    "{\"schema\":\"demmsoo.config.v1\",\"global_config\":{\"path\":\"$FAKE_HOME/.config/demmsoo/config.sh\",\"present\":true},\"manifest\":{\"path\":\"$MANIF_DIR/.demmsoo.ini\",\"searched_from\":\"$MANIF_DIR\"},\"project_config\":{\"path\":null,\"trusted\":false,\"searched_from\":\"$MANIF_DIR\"},\"lockfile\":{\"path\":null},\"command\":{\"name\":\"python\",\"resolved_image\":\"python:3.10-alpine\",\"derived_image\":null,\"custom_run\":[],\"resolved_command\":\"python\"}}" \
    demmsoo config --json python

run_case_in "$JSON_CONFIG_DIR" "demmsoo config rejects an unknown tool" \
    "demmsoo: unknown tool: nosuchtool. Available tools: composer jq node npm npx php python." \
    demmsoo config nosuchtool

run_case_in "$JSON_CONFIG_DIR" "demmsoo config --json rejects an unknown tool" \
    "demmsoo: unknown tool: nosuchtool. Available tools: composer jq node npm npx php python." \
    demmsoo config --json nosuchtool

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

# --- demmsoo lock --check / --json -------------------------------------------

LOCK_CHECK_DIR="$TMP_DIR/lock-check"
mkdir -p "$LOCK_CHECK_DIR"
lock_check_status=0
(cd "$LOCK_CHECK_DIR" && "$DISPATCHER" demmsoo lock --check python >/dev/null 2>&1) || lock_check_status=$?
total=$((total + 1))
if [[ $lock_check_status -eq 1 ]]; then
    printf 'PASS %s\n' "demmsoo lock --check fails when the lockfile is missing"
else
    printf 'FAIL %s\n  status:   %s\n' "demmsoo lock --check fails when the lockfile is missing" "$lock_check_status"
    failures=$((failures + 1))
fi

(cd "$LOCK_CHECK_DIR" && "$DISPATCHER" demmsoo lock python) >/dev/null
lock_check_status=0
(cd "$LOCK_CHECK_DIR" && "$DISPATCHER" demmsoo lock --check python >/dev/null 2>&1) || lock_check_status=$?
total=$((total + 1))
if [[ $lock_check_status -eq 0 ]]; then
    printf 'PASS %s\n' "demmsoo lock --check succeeds when the lockfile is up to date"
else
    printf 'FAIL %s\n  status:   %s\n' "demmsoo lock --check succeeds when the lockfile is up to date" "$lock_check_status"
    failures=$((failures + 1))
fi

run_case_in "$LOCK_CHECK_DIR" "demmsoo lock --json emits a stable document" \
    "{\"schema\":\"demmsoo.lock.v1\",\"path\":\"$LOCK_CHECK_DIR/.demmsoo.lock\",\"tools\":[\"python\"],\"up_to_date\":true}" \
    demmsoo lock --json python

# --- demmsoo add --dry-run / --json ------------------------------------------

ADD_DRY_HOME="$TMP_DIR/add-dry-home"
mkdir -p "$ADD_DRY_HOME/.local/bin"
add_dry_output="$(cd "$WORK_DIR" && HOME="$ADD_DRY_HOME" "$DISPATCHER" demmsoo add php --dry-run </dev/null 2>&1)"
total=$((total + 1))
if [[ $add_dry_output == *"shim:$ADD_DRY_HOME/.local/bin/php"* ]] &&
    [[ $add_dry_output == *'Dry run: nothing was installed.'* ]] &&
    [[ ! -e $ADD_DRY_HOME/.local/bin/php ]]; then
    printf 'PASS %s\n' "demmsoo add --dry-run prints the plan and installs nothing"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo add --dry-run prints the plan and installs nothing" "$add_dry_output"
    failures=$((failures + 1))
fi

add_json_output="$(cd "$WORK_DIR" && HOME="$ADD_DRY_HOME" "$DISPATCHER" demmsoo add php --json </dev/null 2>&1)"
total=$((total + 1))
if [[ $add_json_output == "{\"schema\":\"demmsoo.add.v1\",\"dry_run\":true,\"actions\":[\"shim:$ADD_DRY_HOME/.local/bin/php\"]}" ]] &&
    [[ ! -e $ADD_DRY_HOME/.local/bin/php ]]; then
    printf 'PASS %s\n' "demmsoo add --json emits a stable document"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo add --json emits a stable document" "$add_json_output"
    failures=$((failures + 1))
fi

# --- demmsoo remove --json ---------------------------------------------------

REMOVE_JSON_HOME="$TMP_DIR/remove-json-home"
mkdir -p "$REMOVE_JSON_HOME/.local/bin"
printf '#!/usr/bin/env bash\n# .demmsoo-dispatcher\n' >"$REMOVE_JSON_HOME/.local/bin/php"
chmod +x "$REMOVE_JSON_HOME/.local/bin/php"
remove_json_output="$(cd "$WORK_DIR" && HOME="$REMOVE_JSON_HOME" "$DISPATCHER" demmsoo remove php --json </dev/null 2>&1)"
total=$((total + 1))
if [[ $remove_json_output == '{"schema":"demmsoo.remove.v1","dry_run":true,"tools":["php"],"actions":["shim:'* ]] &&
    [[ $remove_json_output == *'"notes":['* ]] &&
    [[ -e $REMOVE_JSON_HOME/.local/bin/php ]]; then
    printf 'PASS %s\n' "demmsoo remove --json emits a stable document and removes nothing"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo remove --json emits a stable document and removes nothing" "$remove_json_output"
    failures=$((failures + 1))
fi

"$DISPATCHER" demmsoo deny "$PROJ_DIR" >/dev/null

# The lockfile is data: deny revokes the trust of .demmsoo.sh only, the pin
# keeps applying.
run_case_in "$PROJ_DIR" "deny revokes trust but the lockfile pin keeps applying" \
    "$untrusted_warning
$proj_prefix -v $PROJ_DIR:$PROJ_DIR -w $PROJ_DIR -v $FAKE_HOME/.cache/demmsoo/pip:/tmp/pip-cache -e SHELL=/bin/sh -e HOME=/tmp -e PIP_CACHE_DIR=/tmp/pip-cache sha256:fakeimageid python --version" \
    python --version

(cd "$PROJ_DIR" && "$DISPATCHER" demmsoo allow --yes) >/dev/null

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

list_json="$("$DISPATCHER" demmsoo list --all --json </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_json == '{"schema":"demmsoo.list.v1","tools":['* ]] &&
    [[ $list_json == *'"name":"php","image":"php:8.4-alpine","commands":["php"]'* ]] &&
    [[ $list_json == *'"installed":'* ]]; then
    printf 'PASS %s\n' "demmsoo list --json emits a stable JSON document"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo list --json emits a stable JSON document" "$list_json"
    failures=$((failures + 1))
fi

# An empty list says so on stderr instead of printing nothing.
EMPTY_LIST_HOME="$TMP_DIR/empty-list-home"
mkdir -p "$EMPTY_LIST_HOME/.local/bin"
empty_list="$(cd "$WORK_DIR" && HOME="$EMPTY_LIST_HOME" "$DISPATCHER" demmsoo list </dev/null 2>&1)"
total=$((total + 1))
if [[ $empty_list == 'demmsoo: no tools installed. Install one with "demmsoo add TOOL".' ]]; then
    printf 'PASS %s\n' "demmsoo list reports an empty list"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo list reports an empty list" "$empty_list"
    failures=$((failures + 1))
fi

empty_list_json="$(cd "$WORK_DIR" && HOME="$EMPTY_LIST_HOME" "$DISPATCHER" demmsoo list --json </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $empty_list_json == '{"schema":"demmsoo.list.v1","tools":[]}' ]]; then
    printf 'PASS %s\n' "demmsoo list --json reports an empty list"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo list --json reports an empty list" "$empty_list_json"
    failures=$((failures + 1))
fi

# Columns are padded to the longest name and image in the output.
list_all="$("$DISPATCHER" demmsoo list --all </dev/null 2>/dev/null)"
total=$((total + 1))
if [[ $list_all == *'php      php:8.4-alpine'* ]] &&
    [[ $list_all == *'composer composer:2'* ]]; then
    printf 'PASS %s\n' "demmsoo list aligns columns to the longest name"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo list aligns columns to the longest name" "$list_all"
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

(cd "$HOOK_DIR" && "$DISPATCHER" demmsoo allow --yes) >/dev/null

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

# docker missing from PATH: the dispatcher must fail with exit code 4.
NO_DOCKER_BIN="$TMP_DIR/no-docker-bin"
mkdir -p "$NO_DOCKER_BIN"
for tool in bash sh env dirname sed cut sort head tr wc tput grep cat mkdir rm mv cp chmod mktemp id printf; do
    tool_path="$(command -v "$tool" 2>/dev/null || true)"
    if [[ -n $tool_path ]]; then
        ln -sf "$tool_path" "$NO_DOCKER_BIN/$tool"
    fi
done
no_docker_status=0
no_docker_output="$(cd "$WORK_DIR" && PATH="$NO_DOCKER_BIN" "$DISPATCHER" demmsoo search php </dev/null 2>&1)" || no_docker_status=$?
total=$((total + 1))
if [[ $no_docker_status -eq 4 && $no_docker_output == *'docker not found in PATH'* ]]; then
    printf 'PASS %s\n' "demmsoo search exits 4 when docker is missing"
else
    printf 'FAIL %s\n  status:   %s\n  actual:   %s\n' "demmsoo search exits 4 when docker is missing" "$no_docker_status" "$no_docker_output"
    failures=$((failures + 1))
fi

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

run_case "demmsoo search --json emits a stable document" \
    '{"schema":"demmsoo.search.v1","term":"php","results":[{"name":"library/official-tool","official":true,"stars":150,"description":"Official tool with stars","url":"hub.docker.com/_/official-tool"},{"name":"library/official-tool-2","official":true,"stars":50,"description":"Official tool with fewer stars","url":"hub.docker.com/_/official-tool-2"},{"name":"community/star-tool","official":false,"stars":500,"description":"Community tool with many stars","url":"hub.docker.com/r/community/star-tool"},{"name":"community/cool-tool","official":false,"stars":10,"description":"Community maintained tool","url":"hub.docker.com/r/community/cool-tool"}]}' \
    demmsoo search --json php

run_case "demmsoo search --plain prints tab-separated lines" \
    "$(printf 'library/official-tool\t150\ttrue\tOfficial tool with stars\nlibrary/official-tool-2\t50\ttrue\tOfficial tool with fewer stars\ncommunity/star-tool\t500\tfalse\tCommunity tool with many stars\ncommunity/cool-tool\t10\tfalse\tCommunity maintained tool')" \
    demmsoo search --plain php

run_case "demmsoo search --limit caps the results" \
    "$(printf 'library/official-tool\t150\ttrue\tOfficial tool with stars\nlibrary/official-tool-2\t50\ttrue\tOfficial tool with fewer stars')" \
    demmsoo search --limit 2 --plain php

run_case "demmsoo search --limit caps the JSON results" \
    '{"schema":"demmsoo.search.v1","term":"php","results":[{"name":"library/official-tool","official":true,"stars":150,"description":"Official tool with stars","url":"hub.docker.com/_/official-tool"},{"name":"library/official-tool-2","official":true,"stars":50,"description":"Official tool with fewer stars","url":"hub.docker.com/_/official-tool-2"}]}' \
    demmsoo search --limit 2 --json php

run_case "demmsoo search rejects an invalid limit" \
    'demmsoo: Invalid limit: 0. Use a positive integer.' \
    demmsoo search --limit 0 php

run_case "demmsoo search --limit requires a value" \
    'demmsoo: --limit requires a value.' \
    demmsoo search --limit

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

# --- Automation contract: exit codes and JSON schemas ------------------------

# Exit code 0: informational commands.
run_case_status 0 "demmsoo --version exits 0" demmsoo --version
run_case_status 0 "demmsoo --help exits 0" demmsoo --help
run_case_status 0 "demmsoo help exits 0" demmsoo help
run_case_status 0 "demmsoo help SUBCOMMAND exits 0" demmsoo help list
run_case_status 0 "demmsoo list --json exits 0" demmsoo list --json
run_case_status 0 "demmsoo config --json exits 0" demmsoo config --json

contract_status=0
(cd "$WORK_DIR" && PATH="$FAKE_HOME/.local/bin:$PATH" "$DISPATCHER" demmsoo doctor --json >/dev/null 2>&1 </dev/null) || contract_status=$?
total=$((total + 1))
if [[ $contract_status -eq 0 ]]; then
    printf 'PASS %s\n' "demmsoo doctor --json exits 0"
else
    printf 'FAIL %s\n  status:   %s\n' "demmsoo doctor --json exits 0" "$contract_status"
    failures=$((failures + 1))
fi

# Exit code 1: runtime error (skill remove refuses a modified skill).
CONTRACT_SKILLS="$TMP_DIR/contract-skills"
"$DISPATCHER" demmsoo skill install --dir "$CONTRACT_SKILLS" >/dev/null
printf 'modified\n' >>"$CONTRACT_SKILLS/demmsoo/SKILL.md"
contract_status=0
(cd "$WORK_DIR" && "$DISPATCHER" demmsoo skill remove --dir "$CONTRACT_SKILLS" >/dev/null 2>&1 </dev/null) || contract_status=$?
total=$((total + 1))
if [[ $contract_status -eq 1 ]]; then
    printf 'PASS %s\n' "runtime error exits 1 (skill remove refuses a modified skill)"
else
    printf 'FAIL %s\n  status:   %s\n' "runtime error exits 1 (skill remove refuses a modified skill)" "$contract_status"
    failures=$((failures + 1))
fi

# Exit code 1: skill status is not 0 when the skill is missing or outdated.
CONTRACT_MISSING="$TMP_DIR/contract-missing"
contract_status=0
(cd "$WORK_DIR" && "$DISPATCHER" demmsoo skill status --dir "$CONTRACT_MISSING" >/dev/null 2>&1 </dev/null) || contract_status=$?
total=$((total + 1))
if [[ $contract_status -eq 1 ]]; then
    printf 'PASS %s\n' "skill status exits 1 when the skill is missing"
else
    printf 'FAIL %s\n  status:   %s\n' "skill status exits 1 when the skill is missing" "$contract_status"
    failures=$((failures + 1))
fi

contract_status=0
(cd "$WORK_DIR" && "$DISPATCHER" demmsoo skill status --dir "$CONTRACT_SKILLS" >/dev/null 2>&1 </dev/null) || contract_status=$?
total=$((total + 1))
if [[ $contract_status -eq 1 ]]; then
    printf 'PASS %s\n' "skill status exits 1 when the skill is outdated"
else
    printf 'FAIL %s\n  status:   %s\n' "skill status exits 1 when the skill is outdated" "$contract_status"
    failures=$((failures + 1))
fi

# Exit code 4: doctor reports Docker unavailable.
contract_status=0
(cd "$WORK_DIR" && HOME="$TMP_DIR/empty-home" PATH="$NO_DOCKER_BIN" "$DISPATCHER" demmsoo doctor >/dev/null 2>&1 </dev/null) || contract_status=$?
total=$((total + 1))
if [[ $contract_status -eq 4 ]]; then
    printf 'PASS %s\n' "doctor exits 4 when docker is missing"
else
    printf 'FAIL %s\n  status:   %s\n' "doctor exits 4 when docker is missing" "$contract_status"
    failures=$((failures + 1))
fi

# Every --json document carries a versioned schema field.
check_json_schema() {
    local name="$1"
    shift
    local output
    output="$(cd "$WORK_DIR" && "$DISPATCHER" "$@" </dev/null 2>/dev/null)" || true
    total=$((total + 1))
    if [[ $output == "{\"schema\":\"demmsoo.${name}.v1\""* ]]; then
        printf 'PASS %s\n' "demmsoo $name --json carries a versioned schema"
    else
        printf 'FAIL %s\n  actual:   %s\n' "demmsoo $name --json carries a versioned schema" "$output"
        failures=$((failures + 1))
    fi
}

check_json_schema list demmsoo list --json
check_json_schema config demmsoo config --json
check_json_schema doctor demmsoo doctor --json
check_json_schema skill demmsoo skill status --dir "$CONTRACT_SKILLS" --json
check_json_schema run demmsoo run --image alpine:3.20 --json -- true
check_json_schema add demmsoo add php --json
check_json_schema remove demmsoo remove php --json
check_json_schema lock demmsoo lock --json php
check_json_schema allow demmsoo allow --yes --json "$PROJ_DIR"
check_json_schema deny demmsoo deny --json "$PROJ_DIR"

# --- demmsoo completion -------------------------------------------------------

completion_bash="$("$DISPATCHER" demmsoo completion bash </dev/null 2>&1)"
total=$((total + 1))
if [[ $completion_bash == *'complete -F _demmsoo_complete demmsoo'* ]] &&
    [[ $completion_bash == *'add allow completion config deny doctor help list lock remove run search skill'* ]]; then
    printf 'PASS %s\n' "demmsoo completion bash prints a bash completion script"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo completion bash prints a bash completion script" "$completion_bash"
    failures=$((failures + 1))
fi

completion_zsh="$("$DISPATCHER" demmsoo completion zsh </dev/null 2>&1)"
total=$((total + 1))
if [[ $completion_zsh == *'#compdef demmsoo'* ]] &&
    [[ $completion_zsh == *"'completion:Print a shell completion script'"* ]]; then
    printf 'PASS %s\n' "demmsoo completion zsh prints a zsh completion script"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo completion zsh prints a zsh completion script" "$completion_zsh"
    failures=$((failures + 1))
fi

run_case "demmsoo completion requires a shell" \
    'demmsoo: demmsoo completion requires a shell: bash or zsh.' \
    demmsoo completion

run_case "demmsoo completion rejects an unsupported shell" \
    'demmsoo: unsupported shell: fish. Supported: bash, zsh.' \
    demmsoo completion fish

# --- Global --quiet -----------------------------------------------------------

QUIET_HOME="$TMP_DIR/quiet-home"
mkdir -p "$QUIET_HOME/.local/bin"
quiet_output="$(cd "$WORK_DIR" && HOME="$QUIET_HOME" "$DISPATCHER" demmsoo --quiet add php </dev/null 2>&1)"
total=$((total + 1))
if [[ -z $quiet_output && -e $QUIET_HOME/.local/bin/php ]]; then
    printf 'PASS %s\n' "demmsoo --quiet add installs without printing"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo --quiet add installs without printing" "$quiet_output"
    failures=$((failures + 1))
fi

quiet_output="$(cd "$WORK_DIR" && HOME="$QUIET_HOME" "$DISPATCHER" demmsoo --quiet remove php </dev/null 2>&1)"
total=$((total + 1))
if [[ -z $quiet_output && ! -e $QUIET_HOME/.local/bin/php ]]; then
    printf 'PASS %s\n' "demmsoo --quiet remove removes without printing"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo --quiet remove removes without printing" "$quiet_output"
    failures=$((failures + 1))
fi

quiet_output="$(cd "$WORK_DIR" && HOME="$QUIET_HOME" "$DISPATCHER" demmsoo --quiet skill install --dir "$TMP_DIR/quiet-skills" </dev/null 2>&1)"
total=$((total + 1))
if [[ -z $quiet_output && -f $TMP_DIR/quiet-skills/demmsoo/SKILL.md ]]; then
    printf 'PASS %s\n' "demmsoo --quiet skill install installs without printing"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo --quiet skill install installs without printing" "$quiet_output"
    failures=$((failures + 1))
fi

quiet_output="$(cd "$WORK_DIR" && HOME="$QUIET_HOME" "$DISPATCHER" demmsoo --quiet nosuchcommand </dev/null 2>&1)" || true
total=$((total + 1))
if [[ $quiet_output == *'unknown demmsoo subcommand: nosuchcommand'* ]]; then
    printf 'PASS %s\n' "demmsoo --quiet still prints errors"
else
    printf 'FAIL %s\n  actual:   %s\n' "demmsoo --quiet still prints errors" "$quiet_output"
    failures=$((failures + 1))
fi

# --- Summary ----------------------------------------------------------------

printf '\n%s test cases, %s failures\n' "$total" "$failures"
if [[ $failures -gt 0 ]]; then
    exit 1
fi
