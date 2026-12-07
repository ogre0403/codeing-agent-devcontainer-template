#!/bin/sh

set -eu

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh
common_init

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
export HERDR_CONFIG_PATH="${HERDR_CONFIG_PATH:-/opt/herdr/config.toml}"

if [ "$#" -eq 0 ]; then
    cd "$WORKSPACE_FOLDER"
    set -- herdr
fi

exec "$@"
