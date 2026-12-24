# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni
#
# php definition.
#
# Demmsoo runs the official PHP image inside a container and mounts the
# project directory, so no PHP is installed on the host.

# Otherwise the variables are read by the dispatcher when it sources the
# combined registry: ShellCheck cannot see the cross-file usage.
# shellcheck shell=bash disable=SC2034

demmsoo_tool_php() {
    TOOL_NAME='php'
    TOOL_IMAGE='php:8.4-alpine'
    TOOL_COMMANDS=(php)
    TOOL_CONTAINER_COMMAND='php'
    TOOL_ENTRYPOINT=''
    TOOL_USER='host'
    TOOL_ENV=()
    TOOL_MOUNTS=()
    TOOL_CACHE_NAME=''
    TOOL_CACHE_MOUNT=''
    TOOL_CACHE_ENV=()
    TOOL_SERVER_TRIGGER='-S'
    TOOL_SERVER_ENGINE='endpoint'
    TOOL_SERVER_ADAPTERS=()
    TOOL_HOOKS=()
}
