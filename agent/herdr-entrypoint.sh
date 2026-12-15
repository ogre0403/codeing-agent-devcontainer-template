#!/bin/sh

set -eu

# Fix XDG environment and core-state flags BEFORE common_init so prepare_host_user
# prepares ${XDG_STATE_HOME}/herdr-core with the exact target paths and policy.
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/opt/nvim-cache}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-/opt/nvim-data}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-/opt/nvim-state}"
unset XDG_RUNTIME_DIR

if [ "$#" -eq 0 ] && command -v hc >/dev/null 2>&1; then
    export CODING_AGENT_PREPARE_HC_STATE=true
else
    export CODING_AGENT_PREPARE_HC_STATE=false
fi
export CODING_AGENT_HC_STATE_STRICT=false

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh
common_init "$@"

# Custom command passthrough: preserve caller cwd, skip core state/startup, and
# return the command's exact exit code.
if [ "$#" -gt 0 ]; then
    exec "$@"
fi

mkdir -p "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true
chmod 0777 "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true

if [ -n "${WORKSPACE_FOLDER:-}" ] && [ -d "$WORKSPACE_FOLDER" ]; then
    cd "$WORKSPACE_FOLDER"
fi

if command -v hc >/dev/null 2>&1; then
    _hc_rc=0
    if command -v timeout >/dev/null 2>&1; then
        timeout -k 2 5 hc server start >/dev/null 2>&1 || _hc_rc=$?
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c '
import os, signal, subprocess, sys
p = subprocess.Popen(["hc", "server", "start"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
try:
    sys.exit(p.wait(timeout=5))
except subprocess.TimeoutExpired:
    try: os.killpg(p.pid, signal.SIGTERM)
    except ProcessLookupError: pass
    try: p.wait(timeout=2)
    except subprocess.TimeoutExpired:
        try: os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError: pass
        p.wait()
    sys.exit(124)
' || _hc_rc=$?
    else
        echo "herdr-entrypoint: warning: neither timeout nor python3 available; skipping hc server start to avoid blocking shell" >&2
        _hc_rc=127
    fi
    if [ "$_hc_rc" -ne 0 ]; then
        echo "herdr-entrypoint: warning: hc server start failed or timed out (rc=${_hc_rc}); continuing into zsh in degraded mode" >&2
    fi
    unset _hc_rc
fi

exec zsh -l
