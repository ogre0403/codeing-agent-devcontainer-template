#!/bin/sh

set -eu

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh
common_init "$@"

export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/opt/nvim-cache}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-/opt/nvim-data}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-/opt/nvim-state}"
export HERDR_CONFIG_PATH="${HERDR_CONFIG_PATH:-/opt/herdr/config.toml}"
mkdir -p "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true
chmod 0777 "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true

if [ "$#" -eq 0 ]; then
    cd "$WORKSPACE_FOLDER"
    set -- herdr
fi

# herdr needs a valid TTY size. With `docker run --rm -dit` + `docker attach`,
# the container may start before attach resizes the TTY (stty size = 0 0),
# causing herdr to exit with "terminal reported a zero-sized grid".
# When CODING_AGENT_AS_HOST_USER=true, setup_host_user() takes 1-2s (chown),
# giving attach time to resize before herdr starts. When false, herdr starts
# instantly and fails. Wait briefly for a valid size.
case "${1:-}" in
    herdr)
        if [ -t 0 ] || [ -t 1 ]; then
            for _wait in 1 2 3 4 5 6 7 8 9 10; do
                _size=$(stty size 2>/dev/null || echo "0 0")
                _rows=$(printf '%s' "$_size" | cut -d' ' -f1)
                _cols=$(printf '%s' "$_size" | cut -d' ' -f2)
                if [ "${_rows:-0}" -gt 0 ] 2>/dev/null && [ "${_cols:-0}" -gt 0 ] 2>/dev/null; then
                    break
                fi
                sleep 0.2
            done
            _size=$(stty size 2>/dev/null || echo "0 0")
            _rows=$(printf '%s' "$_size" | cut -d' ' -f1)
            _cols=$(printf '%s' "$_size" | cut -d' ' -f2)
            if [ "${_rows:-0}" -eq 0 ] || [ "${_cols:-0}" -eq 0 ]; then
                stty rows 24 cols 80 2>/dev/null || true
            fi
            unset _size _rows _cols _wait
        fi
        ;;
esac

exec "$@"
