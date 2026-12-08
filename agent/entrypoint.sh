#!/bin/sh

set -eu

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh
common_init "$@"

if [ "$#" -eq 0 ]; then
    set -- /usr/bin/tmux
fi

exec "$@"
