#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni
#
# demmsoo remote installer.
#
# One-liner (Docker is the only host requirement):
#
#   curl -fsSL https://raw.githubusercontent.com/matteocastiglioni/demmsoo/main/install.sh | bash
#
# For a prudent two-step install (review the script first, then run it):
#
#   curl -fsSL -o /tmp/demmsoo-install.sh \
#       https://raw.githubusercontent.com/matteocastiglioni/demmsoo/main/install.sh \
#   && bash /tmp/demmsoo-install.sh
#
# Options (as arguments or via install.sh | bash -s -- <options>):
#   --ref REF       Git ref to install (tag, branch or commit). Default: main.
#   --uninstall     Download and run build.sh --uninstall.
#   --images        Passed through to build.sh --uninstall.
#   --config        Passed through to build.sh --uninstall.
#   --force         Passed through to build.sh.
#   --dry-run       Passed through to build.sh --uninstall.
#   -h, --help      Show this help.
#
# The repository is downloaded as a tarball into a temporary directory and
# removed afterwards; the installed files are self-contained in ~/.local/bin.

set -Eeuo pipefail

REPO_SLUG="${DEMMSOO_REPO_SLUG:-matteocastiglioni/demmsoo}"
DEFAULT_REF="main"

REF=""
PASS_ARGS=()

usage() {
    cat <<EOF
Usage: install.sh [OPTIONS]

Download demmsoo from https://github.com/$REPO_SLUG and install it.
Docker is the only requirement: the tools themselves run in containers.

Options:
  --ref REF       Install a specific Git ref (tag, branch or commit).
                  Default: $DEFAULT_REF.
  --uninstall     Remove demmsoo instead of installing it.
  --images        With --uninstall: also delete the tool images.
  --config        With --uninstall: also delete the saved settings.
  --force         Reinstall without asking for confirmation.
  --dry-run       With --uninstall: only show what would be removed.
  -h, --help      Show this help.
EOF
}

for argument in "$@"; do
    case "$argument" in
    --ref)
        printf 'Error: --ref requires a value (use --ref=REF).\n' >&2
        exit 2
        ;;
    --ref=*)
        REF="${argument#--ref=}"
        ;;
    --uninstall)
        PASS_ARGS+=(--uninstall)
        ;;
    --images)
        PASS_ARGS+=(--images)
        ;;
    --config)
        PASS_ARGS+=(--config)
        ;;
    --force)
        PASS_ARGS+=(--force)
        ;;
    --dry-run)
        PASS_ARGS+=(--dry-run)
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

REF="${REF:-$DEFAULT_REF}"

fetch_url() {
    local url="$1" destination="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$destination" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$destination" "$url"
    else
        printf 'Error: curl or wget is required to download demmsoo.\n' >&2
        printf 'Install curl or wget, or clone the repository manually:\n' >&2
        printf '  git clone https://github.com/%s\n' "$REPO_SLUG" >&2
        printf '  cd demmsoo && ./build.sh\n' >&2
        exit 1
    fi
}

if ! command -v tar >/dev/null 2>&1; then
    printf 'Error: tar is required to extract the download.\n' >&2
    exit 1
fi

if [[ ${#PASS_ARGS[@]} -eq 0 ]] && ! command -v docker >/dev/null 2>&1; then
    printf 'Error: Docker is required but was not found.\n' >&2
    printf 'Install it first: https://docs.docker.com/get-docker/\n' >&2
    exit 1
fi

temporary_directory="$(mktemp -d)"
trap 'rm -rf "$temporary_directory"' EXIT

printf 'Downloading demmsoo (%s@%s)...\n' "$REPO_SLUG" "$REF"

archive="$temporary_directory/demmsoo.tar.gz"
fetch_url "https://codeload.github.com/$REPO_SLUG/tar.gz/$REF" "$archive"

mkdir -p "$temporary_directory/src"
tar -xzf "$archive" -C "$temporary_directory/src" --strip-components=1

printf 'Running build.sh...\n'
cd "$temporary_directory/src"
if [[ $REF =~ ^v[0-9] ]]; then
    DEMMSOO_VERSION="$REF" bash ./build.sh "${PASS_ARGS[@]}"
else
    bash ./build.sh "${PASS_ARGS[@]}"
fi

if [[ ${#PASS_ARGS[@]} -eq 0 ]]; then
    printf '\nDone. Open a new terminal or reload your shell configuration, then\ninstall the tools you need:\n'
    printf '  demmsoo add php node\n'
    printf 'Explore more tools with:\n'
    printf '  demmsoo search <term>\n'
fi
