#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni

# Check that a pull request adding a tool touches only its own directory.
#
# The curated registry is designed so that a tool PR adds one directory
# (tools/<name>/definition.sh) and nothing else: build.sh discovers tools by
# scanning the tools/ tree, so no central list needs updating, and shared
# files (core.sh, other definitions) are maintained by the project.
#
# The check is a no-op for pull requests that do not add a tool definition:
# bugfixes and documentation changes are free to touch any file.
#
# Usage:
#   tools/check-tool-pr.sh [BASE_REF]
#
# BASE_REF is the branch or commit to diff against (default: origin/main,
# overridable with the CHECK_BASE environment variable). In a GitHub
# Actions pull_request run, pass the merge-base ref provided by the event.

set -Eeuo pipefail

base="${1:-${CHECK_BASE:-origin/main}}"

# Resolve the diff range once. The three-dot form diffs from the merge base,
# so unrelated commits already on the base branch do not pollute the result.
# When the ref is missing (shallow clone, local run), fall back to the local
# branch name. If neither resolves, fail closed: a missing base ref must not
# silently disable the check.
diff_range=''
for candidate in "$base...HEAD" "${base#origin/}...HEAD"; do
	if git rev-parse --verify --quiet "${candidate%...HEAD}" >/dev/null 2>&1; then
		diff_range="$candidate"
		break
	fi
done
if [[ -z $diff_range ]]; then
	printf 'check-tool-pr: cannot resolve base ref %s; refusing to skip the check.\n' "$base" >&2
	exit 1
fi

# Collect the changed files of the pull request. Rename detection is off on
# purpose: with it on, --name-only reports only the destination path, so a PR
# could move a curated tool definition to a new directory and the deletion of
# the original would never appear in the changed-file list.
changed="$(git diff --name-only --no-renames "$diff_range")"
# No tool definition in the diff: nothing to enforce.
if ! grep -q '^tools/[^/]*/definition\.sh$' <<<"$changed"; then
	exit 0
fi

# The tool directories whose definition file is ADDED by the PR. Modifying
# an existing tool's definition is a change to shared, curated code and
# belongs to a maintainer-reviewed PR, not to a tool PR. With --no-renames a
# rename appears as a deletion plus an addition, so the deleted original is
# reported as a violation instead of being hidden.
added_defs="$(git diff --name-only --no-renames --diff-filter=AR "$diff_range" | grep '^tools/[^/]*/definition\.sh$' || true)"

# No tool definition added: nothing to enforce.
if [[ -z $added_defs ]]; then
	exit 0
fi

tool_dirs="$(sed 's|^tools/||; s|/definition\.sh$||' <<<"$added_defs" | sort -u)"

# Every changed file must belong to one of the added tool directories: a
# tool PR may not touch shared files (dispatcher.sh, build.sh, CI, ...)
# either, not only the other files under tools/.
violations="$(while IFS= read -r file; do
	[[ -n $file ]] || continue
	dir="$(sed 's|^tools/||; s|/.*$||' <<<"$file")"
	if [[ $file != tools/*/* ]] || ! grep -qx "$dir" <<<"$tool_dirs"; then
		printf '%s\n' "$file"
	fi
done <<<"$changed")"

if [[ -n $violations ]]; then
	{
		printf 'A pull request that adds a tool must touch only its own tools/<name>/ directory.\n'
		printf 'Files outside the new tool directory:\n'
		while IFS= read -r file; do
			printf '  - %s\n' "$file"
		done <<<"$violations"
		printf '\nShared files (tools/core.sh, other tool definitions) are maintained by\n'
		printf 'the project. If your tool also needs a new server adapter, open an issue\n'
		printf 'instead: see CONTRIBUTING.md ("Adding a new tool").\n'
	} >&2
	exit 1
fi

printf 'check-tool-pr: OK (tool PR touches only its own directory)\n'
