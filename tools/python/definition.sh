# SPDX-License-Identifier: GPL-2.0-only
# Copyright (C) 2026 Matteo Castiglioni
#
# python definition.

# Otherwise the variables are read by the dispatcher when it sources the
# combined registry: ShellCheck cannot see the cross-file usage.
# shellcheck shell=bash disable=SC2034

# Recognize `python -m http.server` (and `python3 -m http.server`) as a
# development server, so the port is published and the bind address is
# normalized to 0.0.0.0.
detect_python_http_server() {
    local -a arguments=("$@")
    local index argument
    ADAPTER=''

    for ((index = 0; index < ${#arguments[@]}; index++)); do
        argument="${arguments[index]}"
        if [[ $argument == '-m' && ${arguments[index + 1]:-} == 'http.server' ]]; then
            ADAPTER='python-http-server'
            return 0
        elif [[ $argument == '-mhttp.server' ]]; then
            ADAPTER='python-http-server'
            return 0
        fi
    done
    return 1
}

demmsoo_tool_python() {
    TOOL_NAME='python'
    TOOL_IMAGE='python:3.12-alpine'
    TOOL_COMMANDS=(python python3)
    # No image entrypoint (CMD is python3), so the interpreter is explicit.
    TOOL_CONTAINER_COMMAND='python'
    TOOL_ENTRYPOINT=''
    TOOL_USER='host'
    TOOL_ENV=()
    TOOL_MOUNTS=()
    TOOL_CACHE_NAME='pip'
    TOOL_CACHE_MOUNT='/tmp/pip-cache'
    TOOL_CACHE_ENV=(PIP_CACHE_DIR=/tmp/pip-cache)
    TOOL_SERVER_TRIGGER=''
    TOOL_SERVER_ENGINE=''
    TOOL_SERVER_ADAPTERS=(python-http-server)
    TOOL_HOOKS=(python=detect_python_http_server python3=detect_python_http_server)
}
