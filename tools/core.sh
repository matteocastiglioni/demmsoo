# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni
#
# demmsoo tool registry.
#
# Tool definitions live in tools/<name>/definition.sh; build.sh concatenates
# them behind this file into one sourceable registry, which is installed as
# ~/.local/bin/.demmsoo-tools.sh. The dispatcher sources that file and
# resolves tools with a lookup on these functions instead of per-tool `case`
# logic.
#
# Contract fields (all optional unless noted; set as TOOL_* variables in a
# demmsoo_tool_<name> function):
#   TOOL_NAME            Canonical tool name.
#   TOOL_IMAGE           Docker image (official, pulled on demand).
#   TOOL_COMMANDS        Array of shim command names served by this
#                        definition. (Required.)
#   TOOL_CONTAINER_COMMAND  Executable invoked inside the container.
#                        Defaults to the shim command actually invoked.
#   TOOL_ENTRYPOINT      Docker `--entrypoint` override for images shipping
#                        their own entrypoint. Empty = no override.
#   TOOL_USER            'host' (default) or 'root' inside the container.
#   TOOL_ENV             Array of KEY=VALUE environment variables.
#   TOOL_MOUNTS          Array of HOST:CONTAINER[:ro] extra volumes.
#   TOOL_CACHE_NAME      Cache bucket under ~/.cache/demmsoo/. Empty = none.
#   TOOL_CACHE_MOUNT     Container path where the cache bucket is mounted.
#   TOOL_CACHE_ENV       Environment variables required by the tool image,
#                        each pointing to the cache path inside the
#                        container (e.g. npm_config_cache, PIP_CACHE_DIR,
#                        COMPOSER_HOME: these are the variable names the
#                        tool itself reads, not demmsoo conventions).
#   TOOL_SERVER_TRIGGER  Argument that triggers server adaptation (e.g. -S).
#   TOOL_SERVER_ENGINE   Engine used by the trigger: 'endpoint'
#                        (TRIGGER host:port). Empty = no trigger engine.
#   TOOL_SERVER_ADAPTERS Adapter names recognized by argument scanning
#                        (metadata; the specs live in demmsoo_adapter_spec).
#   TOOL_HOOKS           Array of "command=function" pairs. Opt-in hooks run
#                        before docker run and may modify command_args. This
#                        is the declared escape hatch for imperative logic
#                        (the honest exception: detect_package_json_adapter).
#   TOOL_RUN             Array of Dockerfile RUN instructions. When set, the
#                        dispatcher builds a derived image on first use
#                        (demmsoo/<name>:<digest>) from TOOL_IMAGE plus these
#                        instructions; the digest covers base and RUN lines,
#                        so the image is rebuilt only when they change.
#                        Intended for config overrides: it executes arbitrary
#                        build-time code inside the container.

# The TOOL_* variables are set by the tool definitions and read by the
# dispatcher, which sources the combined registry: ShellCheck cannot see the
# cross-file usage.
# shellcheck shell=bash
# shellcheck disable=SC2034

# The tool list is derived from the definitions themselves: every function
# named `demmsoo_tool_<name>` is a tool. Adding a tool means adding its
# directory with its definition, nothing else.
demmsoo_registry_tools() {
    declare -F | sed -n 's/.*declare -f demmsoo_tool_//p'
}

# Adapter spec table: maps an adapter name to its host/port flags and default
# port. This is data that used to live in the dispatcher (set_adapter_spec);
# the engines that consume it stay in the dispatcher.
#
# Custom adapters: a configuration file may define
# `demmsoo_custom_adapter_spec <name>` with the same contract; it is consulted
# first and wins over this table.
demmsoo_adapter_spec() {
    local adapter="$1"

    case "$adapter" in
    vite)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=5173
        ;;
    vite-preview)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=4173
        ;;
    next)
        ADAPTER_HOST_LONG='--hostname'
        ADAPTER_HOST_SHORT='-H'
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT='-p'
        ADAPTER_SERVER_PORT=3000
        ;;
    angular)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=4200
        ;;
    webpack | webpack-dev-server | rspack)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=8080
        ;;
    parcel)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=1234
        ;;
    storybook)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT='-h'
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT='-p'
        ADAPTER_SERVER_PORT=6006
        ;;
    astro | nuxt | vue-cli-service | svelte-kit)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=4321
        if [[ $adapter == nuxt ]]; then
            ADAPTER_SERVER_PORT=3000
        elif [[ $adapter == vue-cli-service ]]; then
            ADAPTER_SERVER_PORT=8080
        elif [[ $adapter == svelte-kit ]]; then
            ADAPTER_SERVER_PORT=5173
        fi
        ;;
    react-scripts)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=3000
        ;;
    docusaurus | browser-sync)
        ADAPTER_HOST_LONG='--host'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=3000
        ;;
    wrangler)
        ADAPTER_HOST_LONG='--ip'
        ADAPTER_HOST_SHORT=''
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=8787
        ;;
    http-server)
        ADAPTER_HOST_LONG='--address'
        ADAPTER_HOST_SHORT='-a'
        ADAPTER_PORT_LONG='--port'
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=8080
        ;;
    python-http-server)
        ADAPTER_HOST_LONG='--bind'
        ADAPTER_HOST_SHORT='-b'
        ADAPTER_PORT_LONG=''
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=8000
        ;;
    serve)
        ADAPTER_HOST_LONG='--listen'
        ADAPTER_HOST_SHORT='-l'
        ADAPTER_PORT_LONG=''
        ADAPTER_PORT_SHORT=''
        ADAPTER_SERVER_PORT=3000
        ;;
    *) return 1 ;;
    esac
}
