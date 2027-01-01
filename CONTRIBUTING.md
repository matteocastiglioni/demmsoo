# Contributing to Demmsoo

Thank you for considering a contribution. This document explains how the
project accepts changes, from a one-line fix to a new tool in the registry.

## Ways to contribute

| Contribution | Where |
|---|---|
| Report a bug | [GitHub issue](https://github.com/matteocastiglioni/demmsoo/issues) |
| Propose a new tool | [GitHub issue](https://github.com/matteocastiglioni/demmsoo/issues) (see [below](#adding-a-new-tool) for the PR path) |
| Fix or extend the documentation | Pull request |
| Fix a bug in the dispatcher or the build | Pull request (an issue first is appreciated for non-trivial bugs) |
| Add a tool to the curated registry | Pull request (see [Adding a new tool](#adding-a-new-tool)) |

## Getting started

```bash
git clone https://github.com/matteocastiglioni/demmsoo.git
cd demmsoo
./build.sh          # install demmsoo from your checkout
./tests/test_dispatcher.sh
```

Docker is not required for the tests. The test suite uses a fake `docker`
binary that records its arguments: nothing is pulled or executed for real.

## Repository layout

```
build.sh              installs (and uninstalls) demmsoo on this machine
dispatcher.sh         the whole runtime: one script, sourced by every shim
install.sh            remote one-liner installer (wraps build.sh)
tests/                test suite (bash tests/test_dispatcher.sh)
tools/
  core.sh             shared plumbing: registry scan, adapter spec table
  check-tool-pr.sh    CI check: a tool PR touches only its own directory
  <tool>/definition.sh  the contract of one tool (or one command family)
skills/demmsoo/       agent skill for using Demmsoo in a project
llms.txt              compact map for LLM tools
AGENTS.md             instructions for AI agents working on this repo
.github/workflows/ci.yml          lint, scope check and test suite on every PR
.github/workflows/sync-llms.yml   copy llms.txt to the website branch
.github/dependabot.yml            keep the pinned actions up to date
```

The dispatcher is intentionally a single file: every shim execs it, and the
tool registry is generated at build time by concatenating `tools/core.sh`
with every `tools/<name>/definition.sh`.

## Adding a new tool

The registry is designed so that **a tool PR touches only its own
directory**. `build.sh` discovers tools by scanning `tools/*/definition.sh`,
so no central list needs updating.

1. Create the directory and the definition:

   ```
   tools/<name>/definition.sh
   ```

   Follow the contract documented at the top of `tools/core.sh`: one
   `demmsoo_tool_<name>` function per shim command, setting the `TOOL_*`
   fields. Look at `tools/jq/definition.sh` for the minimal example and
   `tools/node/definition.sh` for a command family sharing one image.

2. Verify locally:

   ```bash
   ./build.sh --force
   ./tests/test_dispatcher.sh
   ```

   The build fails if two definitions declare the same command, so a clash
   is caught before merge, not at runtime.

3. Open a pull request containing only your `tools/<name>/` directory.

   CI enforces this automatically: the `tools/check-tool-pr.sh` check fails
   when a PR that adds a tool definition also touches other files under
   `tools/` (shared plumbing or another tool's definition). You can run it
   locally before pushing:

   ```bash
   tools/check-tool-pr.sh origin/main
   ```

Rules for a definition file:

1. `definition.sh` defines one or more `demmsoo_tool_<name>` functions that
   set the `TOOL_*` contract fields (the full field list is documented at
   the top of `tools/core.sh` and in the main README under
   [Overridable fields](README.md#overridable-fields)).
2. One function per shim command: hooks and per-command overrides
   (`.demmsoo.ini` sections, lockfile pins) are per command, so `node`,
   `npm` and `npx` are three functions, not one with
   `TOOL_COMMANDS=(node npm npx)`. Helpers shared by the definitions of the
   directory (like `demmsoo_node_family`) stay in the same file, above the
   functions that call them.
3. `definition.sh` is the only file under `tools/<name>/` that is executed.
   Anything else (`README.md`, examples, fixtures) is documentation and must
   never be sourced.
4. Every shim command must resolve to exactly one tool. `build.sh` fails
   the build when two definitions declare the same command, so a PR is
   checked before it can merge, not at runtime.

Review policy: plain `TOOL_*` assignments are data and are accepted quickly.
Code (`TOOL_HOOKS`, `TOOL_RUN`) executes inside the container or manipulates
command arguments, and is reviewed more strictly: propose an assignment
first, an escape hatch only when there is no other way.

If the tool needs a dev-server adapter that is not in the built-in table
(`demmsoo_adapter_spec` in `tools/core.sh`), open an issue first: adapters
are shared infrastructure and are added by the maintainers, while tools are
accepted as self-contained PRs.

## Pull request guidelines

- Target branch is always `main` (GitHub flow: no `develop`, no staging
  branch).
- One concern per PR: one tool, or one fix. The CI scope check enforces it
  for tool PRs.
- Fill in the PR template (`.github/PULL_REQUEST_TEMPLATE.md`): it lists
  the checks the CI will run, so surprises are caught before review.
- PRs are merged with **squash merge**, so the `main` history stays one
  commit per PR regardless of the intermediate commits.
- The `main` branch is protected: pushes are not allowed, and the CI
  (lint, scope check, tests) must pass before merge.

## Style and conventions

- Bash only, `set -Eeuo pipefail` at the top of every script.
- Indentation: 4 spaces, enforced by shfmt (`shfmt -i 4 -s -w`).
- Lint before pushing:

  ```bash
  ./tools/bin/shellcheck --severity=style dispatcher.sh tools/core.sh tools/*/definition.sh
  ./tools/bin/shfmt -i 4 -s -w dispatcher.sh tools/core.sh tools/*/definition.sh
  ```

  (`tools/setup-linters.sh` downloads the pinned ShellCheck and shfmt
  binaries into `tools/bin/`.)
- Naming:
  - `demmsoo_` prefix for every function exposed to configuration files
    (`demmsoo_tool_<name>`, `demmsoo_override_<command>`,
    `demmsoo_register_tool`, ...). The prefix is part of the mechanism: the
    dispatcher discovers tools by function name.
  - `TOOL_` prefix for the contract fields set by tool definitions and read
    by the dispatcher (`TOOL_IMAGE`, `TOOL_COMMANDS`, ...).
  - `ADAPTER_` prefix for the server adapter spec fields.
- Every user-facing behavior change is reflected in `README.md` in the same
  PR.

## Commit messages

Plain, imperative, one line:

```
add bun to the curated registry
fix port publishing for --demmsoo-port HOST:CONTAINER
```

## Tests

Run the full suite before every PR:

```bash
bash tests/test_dispatcher.sh
```

The suite covers the dispatcher end to end (tool resolution, manifest
parsing, lockfile, server adaptation, custom tools, remove). A PR that
changes behavior must extend the suite; a PR that only adds a tool
definition usually does not need new tests, because the build-time
duplicate-command check covers it.

## Licensing

By submitting a pull request, you agree that your contributions will be
licensed under the project license, GPL-2.0-only (see `LICENSE` and
`NOTICE`).

Please add a `Signed-off-by:` line to your commits (Developer Certificate of
Origin, https://developercertificate.org/):

```
Signed-off-by: Your Name <you@example.com>
```

This certifies that you wrote the contribution or have the right to submit it
under the project license. It is not a copyright assignment: you keep your
copyright.

## Code of conduct

Participation in this project is governed by the
[Code of Conduct](CODE_OF_CONDUCT.md). Report unacceptable behavior to
hello@demmsoo.com.
