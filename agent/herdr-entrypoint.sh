#!/bin/sh

set -eu

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh
common_init

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"

if [ "$#" -eq 0 ]; then
    cd "$WORKSPACE_FOLDER"
    set -- herdr
fi

exec "$@"
