# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni
#
# node family definitions: node, npm and npx.
#
# The three commands share one image, one npm cache bucket and the dev-server
# adapter engine, so they live in a single directory. Each command is a
# distinct tool definition (one demmsoo_tool_<name> function per command) so
# that hooks and per-command overrides (.demmsoo.ini sections, lockfile pins)
# keep working.

# The TOOL_* variables are read by the dispatcher when it sources the
# combined registry: ShellCheck cannot see the cross-file usage.
# shellcheck shell=bash disable=SC2034

# Shared fields for the node family (node, npm, npx).
demmsoo_node_family() {
    TOOL_IMAGE='node:22-alpine'
    TOOL_ENTRYPOINT=''
    TOOL_USER='host'
    TOOL_ENV=()
    TOOL_MOUNTS=()
    TOOL_CACHE_NAME='node'
    TOOL_CACHE_MOUNT='/tmp/npm-cache'
    TOOL_CACHE_ENV=(npm_config_cache=/tmp/npm-cache)
    TOOL_SERVER_TRIGGER=''
    TOOL_SERVER_ENGINE=''
    TOOL_SERVER_ADAPTERS=(
        vite vite-preview next angular webpack webpack-dev-server rspack
        parcel storybook astro nuxt vue-cli-service react-scripts
        docusaurus wrangler http-server serve browser-sync
    )
    TOOL_HOOKS=()
}

demmsoo_tool_node() {
    demmsoo_node_family
    TOOL_NAME='node'
    TOOL_COMMANDS=(node)
    TOOL_CONTAINER_COMMAND='node'
    TOOL_CACHE_NAME=''
    TOOL_CACHE_MOUNT=''
    TOOL_CACHE_ENV=()
    TOOL_HOOKS=(node=detect_adapter_in_args)
}

demmsoo_tool_npm() {
    demmsoo_node_family
    TOOL_NAME='npm'
    TOOL_COMMANDS=(npm)
    TOOL_CONTAINER_COMMAND='npm'
    TOOL_HOOKS=(npm=detect_package_json_adapter)
}

demmsoo_tool_npx() {
    demmsoo_node_family
    TOOL_NAME='npx'
    TOOL_COMMANDS=(npx)
    TOOL_CONTAINER_COMMAND='npx'
    TOOL_HOOKS=(npx=detect_adapter_in_args)
}
