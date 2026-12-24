# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni
#
# composer definition.

# Otherwise the variables are read by the dispatcher when it sources the
# combined registry: ShellCheck cannot see the cross-file usage.
# shellcheck shell=bash disable=SC2034

demmsoo_tool_composer() {
    TOOL_NAME='composer'
    TOOL_IMAGE='composer:2'
    TOOL_COMMANDS=(composer)
    TOOL_CONTAINER_COMMAND='composer'
    TOOL_ENTRYPOINT=''
    TOOL_USER='host'
    TOOL_ENV=()
    TOOL_MOUNTS=()
    TOOL_CACHE_NAME='composer'
    TOOL_CACHE_MOUNT='/tmp/composer-home'
    TOOL_CACHE_ENV=(
        COMPOSER_HOME=/tmp/composer-home
        COMPOSER_CACHE_DIR=/tmp/composer-home/cache
    )
    TOOL_SERVER_TRIGGER=''
    TOOL_SERVER_ENGINE=''
    TOOL_SERVER_ADAPTERS=()
    TOOL_HOOKS=()
}
