# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni
#
# jq definition.

# Otherwise the variables are read by the dispatcher when it sources the
# combined registry: ShellCheck cannot see the cross-file usage.
# shellcheck shell=bash disable=SC2034

demmsoo_tool_jq() {
    TOOL_NAME='jq'
    TOOL_IMAGE='ghcr.io/jqlang/jq:1.7.1'
    TOOL_COMMANDS=(jq)
    # The image ENTRYPOINT is /jq; command args are passed verbatim.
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
