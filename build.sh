#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni

set -Eeuo pipefail

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

if [[ -z ${HOME:-} ]]; then
    printf '%s\n' 'Error: HOME is not set.' >&2
    exit 1
fi

BIN_PATH="$HOME/.local/bin"

FORCE=false
UNINSTALL=false

usage() {
    cat <<'EOF'
Usage: ./build.sh [OPTIONS]

Install or remove the demmsoo command. Demmsoo runs developer tools
(PHP, Node.js, Composer, ...) inside Docker containers, so nothing has
to be installed on your machine.

Installation writes only five small files into ~/.local/bin and adds
that directory to your PATH. No tool is preinstalled: run "demmsoo add php"
when you need one, and its official image is downloaded on first use.

Options:
  --install       Install demmsoo (default when no option is given).
  --uninstall     Remove demmsoo and everything it installed: tool
                  commands, PATH entry and caches.
  --images        With --uninstall: also delete the tool images
                  downloaded from Docker Hub. Images in use by a running
                  container are kept.
  --config        With --uninstall: also delete your settings stored in
                  ~/.config/demmsoo.
  --force         Reinstall without asking for confirmation.
  --dry-run       With --uninstall: only show what would be removed.
  -h, --help      Show this help.
EOF
}

for argument in "$@"; do
    case "$argument" in
    --install) ;;
    --uninstall)
        UNINSTALL=true
        ;;
    --images)
        UNINSTALL_IMAGES=true
        ;;
    --config)
        UNINSTALL_CONFIG=true
        ;;
    --force)
        FORCE=true
        ;;
    --dry-run)
        DRY_RUN=true
        ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        printf 'Error: unknown option: %s\n\n' "$argument" >&2
        usage >&2
        exit 2
        ;;
    esac
done

if [[ $UNINSTALL == true ]]; then
    shell_name="${SHELL##*/}"
    case "$shell_name" in
    zsh) shell_rc="$HOME/.zshrc" ;;
    bash) shell_rc="$HOME/.bashrc" ;;
    *) shell_rc="$HOME/.profile" ;;
    esac

    BLOCK_START='# >>> demmsoo >>>'
    BLOCK_END='# <<< demmsoo <<<'

    # Removal entries use a "<kind>:<target>" prefix so the execution step
    # knows exactly how to remove each item. Display strips the prefix.
    removals=()
    notes=()

    # 1. Core files.
    for f in "$BIN_PATH/demmsoo" "$BIN_PATH/.demmsoo-dispatcher" "$BIN_PATH/.demmsoo-tools.sh" "$BIN_PATH/.demmsoo-LICENSE" "$BIN_PATH/.demmsoo-skill.md"; do
        if [[ -f $f ]]; then
            removals+=("file:$f")
        fi
    done

    # 2. Tool shims: regular, non-symlink files in BIN_PATH that call the
    #    dispatcher. Extraneous files are never touched.
    if [[ -d $BIN_PATH ]]; then
        while IFS= read -r -d '' f; do
            if [[ -f $f && ! -L $f ]]; then
                case "$f" in
                "$BIN_PATH/demmsoo" | "$BIN_PATH/.demmsoo-dispatcher" | "$BIN_PATH/.demmsoo-tools.sh" | "$BIN_PATH/.demmsoo-LICENSE" | "$BIN_PATH/.demmsoo-skill.md")
                    continue
                    ;;
                esac
                removals+=("file:$f")
            fi
        done < <(grep -rlZ -F "$BIN_PATH/.demmsoo-dispatcher" "$BIN_PATH" 2>/dev/null || true)
    fi

    # 3. PATH block in the shell rc.
    # The single quotes below are intentional: the literal $HOME must be
    # written to the rc file so it expands at login time.
    # shellcheck disable=SC2016
    if [[ -f $shell_rc ]] && grep -qF "$BLOCK_START" "$shell_rc"; then
        removals+=("rc-block:$shell_rc")
    elif grep -Fq 'export PATH="$HOME/.local/bin:$PATH"' "$shell_rc" 2>/dev/null; then
        # The single quotes are intentional: the literal $HOME must be written
        # to the rc file so it expands at login time.
        notes+=("PATH: $shell_rc sets ~/.local/bin outside the demmsoo block; left untouched because other tools may depend on it.")
    fi

    # 4. Docker images.
    if command -v docker >/dev/null 2>&1; then
        while IFS= read -r image_id; do
            [[ -n $image_id ]] || continue
            image_name="$(docker inspect --format '{{ index .RepoTags 0 }}' "$image_id" 2>/dev/null || true)"
            if [[ -n $image_name ]]; then
                running="$(docker ps --filter ancestor="$image_id" --format '{{.ID}}' | head -1 || true)"
                if [[ -n $running ]]; then
                    notes+=("image: $image_name is in use by a running container; kept.")
                else
                    removals+=("image:$image_name")
                fi
            fi
        done < <(docker images --filter reference='demmsoo/*' --format '{{.ID}}' 2>/dev/null)

        if [[ ${UNINSTALL_IMAGES:-false} == true && -f "$BIN_PATH/.demmsoo-tools.sh" ]]; then
            base_images="$(grep -oE "TOOL_IMAGE='[^']+'" "$BIN_PATH/.demmsoo-tools.sh" 2>/dev/null | sed "s/TOOL_IMAGE='//; s/'$//" | sort -u || true)"
            while IFS= read -r image_name; do
                [[ -n $image_name ]] || continue
                image_id="$(docker images --format '{{.ID}}' -- "$image_name" 2>/dev/null | head -1 || true)"
                [[ -n $image_id ]] || continue
                running="$(docker ps --filter ancestor="$image_id" --format '{{.ID}}' | head -1 || true)"
                if [[ -n $running ]]; then
                    notes+=("image: $image_name is in use by a running container; kept.")
                else
                    removals+=("image:$image_name")
                fi
            done <<<"$base_images"
        fi
    fi

    # 5. Caches and trust store.
    cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/demmsoo"
    if [[ -d $cache_dir ]]; then
        removals+=("dir:$cache_dir")
    fi

    # 6. Global config (only with --config).
    config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/demmsoo"
    if [[ ${UNINSTALL_CONFIG:-false} == true && -d $config_dir ]]; then
        removals+=("dir:$config_dir")
    elif [[ -d $config_dir ]]; then
        notes+=("config: your settings in $config_dir were kept; run again with --config to remove them.")
    fi

    # Report and execute.
    printf 'Uninstalling demmsoo from %s\n' "$HOME"
    printf '%s\n' '---------------------------'
    if [[ ${#removals[@]} -eq 0 ]]; then
        printf '%s\n' 'Nothing found to remove.'
    else
        for r in "${removals[@]}"; do
            printf '  remove: %s\n' "${r#*:}"
        done
    fi
    for n in "${notes[@]}"; do
        printf '  note:   %s\n' "$n"
    done
    printf '%s\n' '---------------------------'

    if [[ ${DRY_RUN:-false} == true ]]; then
        printf '%s\n' 'Dry run: nothing was removed.'
        exit 0
    fi

    if [[ ${#removals[@]} -gt 0 ]]; then
        if [[ $FORCE != true && -t 0 ]]; then
            read -r -p 'Proceed with removal? (y/n) ' answer
            case "$answer" in
            y | Y) ;;
            *)
                printf '%s\n' 'Aborted.'
                exit 0
                ;;
            esac
        fi

        for r in "${removals[@]}"; do
            kind="${r%%:*}"
            target="${r#*:}"
            case "$kind" in
            file)
                rm -f "$target" || true
                ;;
            dir)
                rm -rf "$target" || true
                ;;
            image)
                docker rmi -f "$target" >/dev/null 2>&1 || true
                ;;
            rc-block)
                sed -i "/^$BLOCK_START\$/,/^$BLOCK_END\$/d" "$target" || true
                ;;
            esac
        done
        printf '%s\n' 'Uninstall complete.'
    fi

    exit 0
fi

mkdir -p "$BIN_PATH"

should_install_file() {
    local path="$1"
    local answer

    if [[ -L $path ]]; then
        printf 'Error: refusing to overwrite the symlink %s\n' "$path" >&2
        return 1
    fi

    if [[ $FORCE == true ]]; then
        return 0
    fi

    if [[ -e $path ]]; then
        if [[ ! -t 0 ]]; then
            printf 'Skipping existing file: %s\n' "$path" >&2
            return 1
        fi

        read -r -p "The file $path already exists. Overwrite it? [y/N] " answer
        case "$answer" in
        y | Y)
            return 0
            ;;
        *)
            return 1
            ;;
        esac
    fi

    return 0
}

if ! should_install_file "$BIN_PATH/demmsoo"; then
    printf '%s\n' 'Cancelled: nothing was installed and the existing files were left untouched.'
    exit 0
fi

DISPATCHER_FILE="$SCRIPT_DIR/dispatcher.sh"
if [[ ! -f $DISPATCHER_FILE ]]; then
    printf 'Error: dispatcher file not found: %s\n' "$DISPATCHER_FILE" >&2
    exit 1
fi
DISPATCHER=$(cat "$DISPATCHER_FILE")

# Embed the version: an explicit DEMMSOO_VERSION wins, then the git tag of
# the checkout, then 'dev' (a source tarball without git metadata).
if [[ -z ${DEMMSOO_VERSION:-} ]]; then
    if command -v git >/dev/null 2>&1 && git -C "$SCRIPT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        DEMMSOO_VERSION="$(git -C "$SCRIPT_DIR" describe --tags --always --dirty 2>/dev/null || true)"
    fi
fi
DEMMSOO_VERSION="${DEMMSOO_VERSION:-dev}"
version_placeholder="DEMMSOO_VERSION='dev'"
version_value="DEMMSOO_VERSION='$DEMMSOO_VERSION'"
DISPATCHER="${DISPATCHER//$version_placeholder/$version_value}"

# The curated registry is assembled from tools/core.sh plus every tool
# definition file tools/<name>/definition.sh, in a stable order (sorted by
# directory name). The combined text is installed as one self-contained
# file, ~/.local/bin/.demmsoo-tools.sh, so the installed command never needs
# the repository.
REGISTRY_CORE="$SCRIPT_DIR/tools/core.sh"
if [[ ! -f $REGISTRY_CORE ]]; then
    printf 'Error: registry core not found: %s\n' "$REGISTRY_CORE" >&2
    exit 1
fi

DEFINITION_FILES=()
while IFS= read -r definition_file; do
    DEFINITION_FILES+=("$definition_file")
done < <(find "$SCRIPT_DIR/tools" -mindepth 2 -maxdepth 2 -name definition.sh -print | sort)

if [[ ${#DEFINITION_FILES[@]} -eq 0 ]]; then
    printf 'Error: no tool definitions found under %s/<tool>/definition.sh\n' "$SCRIPT_DIR/tools" >&2
    exit 1
fi

REGISTRY="$(cat "$REGISTRY_CORE")"
for definition_file in "${DEFINITION_FILES[@]}"; do
    REGISTRY+=$'\n'"$(cat "$definition_file")"
done

# Every shim command must resolve to exactly one tool: two definitions
# serving the same command would silently mask each other at runtime, so a
# duplicate is a build error, not a warning. The registry is sourced in a
# scratch shell and each demmsoo_tool_* function is called to read
# TOOL_COMMANDS.
registry_check=$(mktemp "${TMPDIR:-/tmp}/demmsoo-registry.XXXXXX")
trap 'rm -f "$registry_check"' EXIT
printf '%s\n' "$REGISTRY" >"$registry_check"
command_clash=$(bash -c '
    source "$1" || exit 1
    declare -A owner=()
    clash=""
    for tool in $(demmsoo_registry_tools); do
        "demmsoo_tool_${tool}"
        for cmd in "${TOOL_COMMANDS[@]}"; do
            if [[ -n ${owner[$cmd]+x} && ${owner[$cmd]} != "$tool" ]]; then
                clash="$clash $cmd(${owner[$cmd]},$tool)"
            else
                owner[$cmd]="$tool"
            fi
        done
    done
    printf "%s" "$clash"
' bash "$registry_check" 2>/dev/null) || true
if [[ -n $command_clash ]]; then
    printf 'Error: conflicting tool definitions for:%s\n' "$command_clash" >&2
    exit 1
fi
rm -f "$registry_check"
trap - EXIT

SHIM=$(
    cat <<'SHIM'
#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni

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
)

write_file() {
    local destination="$1"
    local content="$2"
    local mode="${3:-755}"
    local temporary_file

    # Refuse to replace a symlink: mv -f would follow it, and a symlink to a
    # directory would move the file outside ~/.local/bin.
    if [[ -L $destination ]]; then
        printf 'Error: refusing to overwrite the symlink %s\n' "$destination" >&2
        return 1
    fi

    temporary_file="$(mktemp "${destination}.XXXXXX")"
    printf '%s\n' "$content" >"$temporary_file"
    chmod "$mode" "$temporary_file"
    mv -f "$temporary_file" "$destination"
}

LICENSE_FILE="$SCRIPT_DIR/LICENSE"
if [[ ! -f $LICENSE_FILE ]]; then
    printf 'Error: license file not found: %s\n' "$LICENSE_FILE" >&2
    exit 1
fi
LICENSE_TEXT=$(cat "$LICENSE_FILE")

# The agent skill is embedded in the installed files so "demmsoo skill
# install" works offline and always matches the installed version.
SKILL_FILE="$SCRIPT_DIR/skills/demmsoo/SKILL.md"
if [[ ! -f $SKILL_FILE ]]; then
    printf 'Error: skill file not found: %s\n' "$SKILL_FILE" >&2
    exit 1
fi
SKILL_TEXT=$(cat "$SKILL_FILE")

write_file "$BIN_PATH/demmsoo" "$SHIM"
write_file "$BIN_PATH/.demmsoo-dispatcher" "$DISPATCHER"
write_file "$BIN_PATH/.demmsoo-tools.sh" "$REGISTRY"
write_file "$BIN_PATH/.demmsoo-LICENSE" "$LICENSE_TEXT" 644
write_file "$BIN_PATH/.demmsoo-skill.md" "$SKILL_TEXT" 644

shell_name="${SHELL##*/}"
case "$shell_name" in
zsh) shell_rc="$HOME/.zshrc" ;;
bash) shell_rc="$HOME/.bashrc" ;;
*) shell_rc="$HOME/.profile" ;;
esac

touch "$shell_rc"

# The PATH export is written inside a marked block so that the uninstall can
# remove exactly and only the lines demmsoo added.
BLOCK_START='# >>> demmsoo >>>'
BLOCK_END='# <<< demmsoo <<<'

if ! grep -Fq "$BLOCK_START" "$shell_rc"; then
    {
        printf '%s\n' "$BLOCK_START"
        # The single quotes are intentional: the literal $HOME must be written
        # to the rc file so it expands at login time.
        # shellcheck disable=SC2016
        printf '%s\n' 'export PATH="$HOME/.local/bin:$PATH"'
        printf '%s\n' "$BLOCK_END"
    } >>"$shell_rc"
fi

printf '\ndemmsoo installed successfully in %s.\n' "$BIN_PATH"

printf '\nNext steps:\n'
printf '  demmsoo add php node     install the commands you need\n'
printf '  demmsoo search <term>    find more tools on Docker Hub\n'
printf '  demmsoo list --all       show every available tool\n'

printf '\nThe shell configuration %s was updated to include ~/.local/bin in\nthe PATH. Open a new terminal, or run: . %s\n' "$shell_rc" "$shell_rc"
