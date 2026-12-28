#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni

# Download the lint tools (ShellCheck and shfmt) into tools/bin/, pinned to
# fixed versions. The binaries are project-local and gitignored: nothing is
# installed globally on the machine.
#
# Usage: ./tools/setup-linters.sh

set -Eeuo pipefail

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
BIN_DIR="$SCRIPT_DIR/bin"

SHELLCHECK_VERSION='v0.10.0'
SHELLCHECK_TARBALL="shellcheck-$SHELLCHECK_VERSION.linux.x86_64.tar.xz"
SHELLCHECK_URL="https://github.com/koalaman/shellcheck/releases/download/$SHELLCHECK_VERSION/$SHELLCHECK_TARBALL"
SHELLCHECK_SHA256='6c881ab0698e4e6ea235245f22832860544f17ba386442fe7e9d629f8cbedf87'

SHFMT_VERSION='v3.10.0'
SHFMT_BINARY="shfmt_${SHFMT_VERSION}_linux_amd64"
SHFMT_URL="https://github.com/mvdan/sh/releases/download/$SHFMT_VERSION/$SHFMT_BINARY"
SHFMT_SHA256='1f57a384d59542f8fac5f503da1f3ea44242f46dff969569e80b524d64b71dbc'

mkdir -p "$BIN_DIR"

download() {
    local url="$1" destination="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$url" -o "$destination"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$destination" "$url"
    else
        printf 'Error: curl or wget is required to download the lint tools.\n' >&2
        exit 1
    fi
}

# Verify the SHA-256 of a downloaded file against the pinned value. A
# tampered or truncated download must never be extracted or executed.
verify_sha256() {
    local file="$1" expected="$2" actual
    if command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum "$file" | cut -d' ' -f1)"
    elif command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 "$file" | cut -d' ' -f1)"
    else
        printf 'Error: sha256sum or shasum is required to verify the download.\n' >&2
        exit 1
    fi
    if [[ $actual != "$expected" ]]; then
        printf 'Error: checksum mismatch for %s (expected %s, got %s).\n' "$file" "$expected" "$actual" >&2
        rm -f "$file"
        exit 1
    fi
}

if [[ ! -x "$BIN_DIR/shellcheck" ]]; then
    printf 'Downloading ShellCheck %s...\n' "$SHELLCHECK_VERSION"
    temporary_file="$(mktemp)"
    download "$SHELLCHECK_URL" "$temporary_file"
    verify_sha256 "$temporary_file" "$SHELLCHECK_SHA256"
    tar -xJf "$temporary_file" -C "$BIN_DIR" --strip-components=1 "shellcheck-$SHELLCHECK_VERSION/shellcheck"
    rm -f "$temporary_file"
    chmod +x "$BIN_DIR/shellcheck"
else
    printf 'ShellCheck already present: %s\n' "$BIN_DIR/shellcheck"
fi

if [[ ! -x "$BIN_DIR/shfmt" ]]; then
    printf 'Downloading shfmt %s...\n' "$SHFMT_VERSION"
    temporary_file="$(mktemp)"
    download "$SHFMT_URL" "$temporary_file"
    verify_sha256 "$temporary_file" "$SHFMT_SHA256"
    mv -f "$temporary_file" "$BIN_DIR/shfmt"
    chmod 755 "$BIN_DIR/shfmt"
else
    printf 'shfmt already present: %s\n' "$BIN_DIR/shfmt"
fi

printf '\nLint tools ready in %s:\n' "$BIN_DIR"
"$BIN_DIR/shellcheck" --version | sed -n '2p'
"$BIN_DIR/shfmt" --version
