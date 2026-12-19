# Curated tools

This directory contains the tools that ship with demmsoo. Each subdirectory
defines one tool (or one family of commands, like `node`/`npm`/`npx`) that
demmsoo can run inside a Docker container: the image to use, the commands it
provides, its cache and its dev-server behavior.

The curated registry is a directory of self-contained tool definitions. At
build time `build.sh` concatenates `core.sh` plus every `tools/<name>/definition.sh`
into one registry file, which is installed as `~/.local/bin/.demmsoo-tools.sh`,
so the installed command never needs this repository.

```
tools/
  core.sh          shared plumbing: demmsoo_registry_tools, demmsoo_adapter_spec
  <tool>/
    definition.sh  the contract of one tool (or one command family)
```

Adding a curated tool means adding one directory with its `definition.sh`,
nothing else.

A minimal definition:

```bash
# tools/jq/definition.sh
demmsoo_tool_jq() {
    TOOL_NAME='jq'
    TOOL_IMAGE='ghcr.io/jqlang/jq:1.7.1'
    TOOL_COMMANDS=(jq)
    # ... remaining optional fields, see the contract in core.sh
}
```

The full field list (`TOOL_IMAGE`, `TOOL_COMMANDS`, `TOOL_CACHE_NAME`, ...)
is documented at the top of `core.sh` and in the main README under
[Overridable fields](../README.md#overridable-fields).

## Rules for a definition file

1. `definition.sh` defines one or more `demmsoo_tool_<name>` functions that
   set the `TOOL_*` contract fields (the full field list is documented at
   the top of `core.sh`).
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

## Review policy

Plain `TOOL_*` assignments are data and are accepted quickly. Code
(`TOOL_HOOKS`, `TOOL_RUN`) executes inside the container or manipulates
command arguments, and is reviewed more strictly: propose an assignment
first, an escape hatch only when there is no other way.

## Proposing a tool

1. `mkdir tools/<name>` and write `tools/<name>/definition.sh` following the
   contract in `core.sh`.
2. Run `./build.sh --force` and `./tests/test_dispatcher.sh`: the build must
   pass the duplicate-command check, the tests must keep passing.
3. Open a pull request containing only your `tools/<name>/` directory.

The general contribution workflow (issues vs pull requests, style, commit
messages) is in [CONTRIBUTING.md](../CONTRIBUTING.md).
