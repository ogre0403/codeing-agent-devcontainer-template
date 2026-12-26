#!/bin/sh

# Persistent herdr-core (hc) machine entrypoint (SSH-free).
#
# External clients connect via `hc machine add --name <name> --via 'docker exec -i ... sh -c'`.
# The entrypoint fixes the XDG/session environment before common_init, drops to the
# configured host user (when enabled) with strict identity verification, starts `hc server`,
# handles SIGTERM/SIGINT gracefully, and monitors core health in the foreground.

set -eu

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh

# --- Pre-checks and environment pinning BEFORE common_init -----------------
if [ ! -x /usr/local/bin/hc ]; then
    echo "herdr-remote-entrypoint: /usr/local/bin/hc is not installed." >&2
    echo "Rebuild the image with INSTALL_HERDR=true." >&2
    exit 1
fi

if _is_host_user_enabled; then
    case "${HOST_UID:-}" in
        ''|0*|*[!0-9]*)
            echo "herdr-remote-entrypoint: invalid or empty HOST_UID='${HOST_UID:-}' (must be a positive non-zero integer when CODING_AGENT_AS_HOST_USER=true)" >&2
            exit 1
            ;;
    esac
    case "${HOST_GID:-}" in
        ''|0*|*[!0-9]*)
            echo "herdr-remote-entrypoint: invalid or empty HOST_GID='${HOST_GID:-}' (must be a positive non-zero integer when CODING_AGENT_AS_HOST_USER=true)" >&2
            exit 1
            ;;
    esac
    export HOST_USER="${HOST_USER:-coding-agent}"
fi

export HC_SESSION=default
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/opt/nvim-cache}"
export XDG_CONFIG_HOME=/opt
export XDG_DATA_HOME="${XDG_DATA_HOME:-/opt/nvim-data}"
export XDG_STATE_HOME=/opt/nvim-state
unset HC_SOCKET XDG_RUNTIME_DIR
export CODING_AGENT_PREPARE_HC_STATE=true
export CODING_AGENT_HC_STATE_STRICT=true

common_init "$@"

# --- Secondary host-user verification after privilege drop -----------------
if _is_host_user_enabled; then
    _expected_user="${HOST_USER:-coding-agent}"
    _actual_uid="$(id -u)"
    _actual_gid="$(id -g)"
    _actual_user="$(id -un)"

    if [ "$_actual_uid" != "$HOST_UID" ]; then
        echo "herdr-remote-entrypoint: UID mismatch after drop: expected=${HOST_UID}, actual=${_actual_uid}" >&2
        exit 1
    fi
    if [ "$_actual_gid" != "$HOST_GID" ]; then
        echo "herdr-remote-entrypoint: GID mismatch after drop: expected=${HOST_GID}, actual=${_actual_gid}" >&2
        exit 1
    fi
    if [ "$_actual_user" != "$_expected_user" ]; then
        echo "herdr-remote-entrypoint: username mismatch after drop: expected=${_expected_user}, actual=${_actual_user}" >&2
        exit 1
    fi

    if [ -S /var/run/docker.sock ]; then
        _expected_docker_gid="${HOST_DOCKER_GID:-}"
        if [ -z "$_expected_docker_gid" ]; then
            _expected_docker_gid="$(stat -c %g /var/run/docker.sock 2>/dev/null || stat -f %g /var/run/docker.sock 2>/dev/null || true)"
        fi
        if [ -n "$_expected_docker_gid" ] && [ "$_expected_docker_gid" != "0" ]; then
            case " $(id -G) " in
                *" ${_expected_docker_gid} "*) ;;
                *)
                    echo "herdr-remote-entrypoint: missing docker supplementary group GID=${_expected_docker_gid} in id -G ($(id -G))" >&2
                    exit 1
                    ;;
            esac
        fi
    fi
    unset _expected_user _actual_uid _actual_gid _actual_user _expected_docker_gid
fi

mkdir -p "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true
chmod 0777 "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true

if [ -n "${WORKSPACE_FOLDER:-}" ] && [ -d "$WORKSPACE_FOLDER" ]; then
    cd "$WORKSPACE_FOLDER"
elif [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
    cd "$HOME"
fi

CORE_LOG="${XDG_STATE_HOME}/herdr-core/${HC_SESSION}/core.log"

_dump_core_log() {
    if [ -f "$CORE_LOG" ]; then
        echo "herdr-remote-entrypoint: --- tail ${CORE_LOG} ---" >&2
        tail -n 100 "$CORE_LOG" >&2 || true
        echo "herdr-remote-entrypoint: --- end core.log ---" >&2
    else
        echo "herdr-remote-entrypoint: core.log not found at ${CORE_LOG}" >&2
    fi
}

# --- Signal handling (registered BEFORE starting core so early stop works) -
_SHUTTING_DOWN=0
_WAIT_PID=""

_run_hc_server_command() {
    _hard_deadline="${1:-}"
    _server_command="${2:-status}"
    if [ "$_SHUTTING_DOWN" -eq 1 ]; then
        return 1
    fi
    _probe_rc=0
    # Run probe + strict JSON validation inside a single interruptible python3 process
    # using the exact absolute monotonic deadline (no mktemp or startup drift).
    python3 - "$_hard_deadline" "$_server_command" <<'PY' &
import json
import os
import signal
import subprocess
import sys
import time

deadline_arg = sys.argv[1]
hard_deadline = float(deadline_arg) if deadline_arg else None
server_command = sys.argv[2]
proc = None

def _on_sig(signum, frame):
    if proc is not None:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    sys.exit(128 + signum)

signal.signal(signal.SIGTERM, _on_sig)
signal.signal(signal.SIGINT, _on_sig)

now = time.monotonic()
effective_end = now + (7.0 if server_command == "start" else 2.0)
if hard_deadline is not None and hard_deadline < effective_end:
    effective_end = hard_deadline

now = time.monotonic()
if now >= effective_end:
    sys.exit(124)

remaining = effective_end - now
grace = min(2.0, remaining * 0.3) if server_command == "start" else min(0.5, remaining * 0.25)
term_at = max(now, effective_end - grace)

proc = subprocess.Popen(
    ["/usr/local/bin/hc", "server", server_command, "--json"],
    stdout=subprocess.PIPE,
    stderr=None if server_command == "start" else subprocess.DEVNULL,
    text=True,
    start_new_session=True,
    close_fds=True,
)

try:
    out, _ = proc.communicate(timeout=max(0.0, term_at - time.monotonic()))
except subprocess.TimeoutExpired:
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    try:
        proc.communicate(timeout=max(0.0, effective_end - time.monotonic()))
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()
    sys.exit(124)

if proc.returncode != 0 or not out:
    sys.exit(1)

try:
    data = json.loads(out)
except Exception:
    sys.exit(1)

if not isinstance(data, dict) or "error" in data:
    sys.exit(1)
pid = data.get("pid")
ver = data.get("version")
if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0:
    sys.exit(1)
if not isinstance(ver, str) or not ver.strip():
    sys.exit(1)

if hard_deadline is not None and time.monotonic() > hard_deadline:
    sys.exit(124)

sys.exit(0)
PY
    _WAIT_PID=$!
    wait "$_WAIT_PID" 2>/dev/null || _probe_rc=$?
    _WAIT_PID=""
    if [ "$_SHUTTING_DOWN" -eq 1 ]; then
        return 1
    fi
    return "$_probe_rc"
}

_shutdown() {
    _sig="$1"
    if [ "$_SHUTTING_DOWN" -eq 1 ]; then
        return 0
    fi
    _SHUTTING_DOWN=1
    if [ -n "$_WAIT_PID" ]; then
        kill "$_WAIT_PID" 2>/dev/null || true
    fi
    echo "herdr-remote-entrypoint: received ${_sig}, stopping herdr-core server..." >&2
    _stop_rc=0
    # 6s TERM + 2s KILL grace = 8s hard upper bound, strictly within docker stop -t 10.
    timeout -k 2 6 /usr/local/bin/hc server stop >&2 || _stop_rc=$?
    if [ "$_stop_rc" -eq 0 ]; then
        echo "herdr-remote-entrypoint: herdr-core server stopped gracefully" >&2
        exit 0
    fi
    if [ "$_stop_rc" -eq 124 ] || [ "$_stop_rc" -eq 137 ]; then
        echo "herdr-remote-entrypoint: warning: hc server stop timed out (rc=${_stop_rc})" >&2
    else
        echo "herdr-remote-entrypoint: warning: hc server stop failed (rc=${_stop_rc})" >&2
    fi
    exit "$_stop_rc"
}

trap '_shutdown SIGTERM' TERM
trap '_shutdown SIGINT' INT

_start_persistent_core() {
    _start_rc=0
    # Run in background + wait so SIGTERM/SIGINT interrupts startup immediately.
    timeout -k 2 5 /usr/local/bin/hc server start >&2 &
    _WAIT_PID=$!
    wait "$_WAIT_PID" || _start_rc=$?
    _WAIT_PID=""
    if [ "$_SHUTTING_DOWN" -eq 1 ]; then
        exit 0
    fi
    if [ "$_start_rc" -ne 0 ]; then
        echo "herdr-remote-entrypoint: warning: hc server start returned rc=${_start_rc}; polling status..." >&2
    fi

    _deadline="$(python3 -c 'import time; print(f"{time.monotonic() + 10.0:.6f}")')"
    while :; do
        if [ "$_SHUTTING_DOWN" -eq 1 ]; then
            exit 0
        fi
        if ! python3 -c 'import sys, time; sys.exit(0 if time.monotonic() < float(sys.argv[1]) else 1)' "$_deadline"; then
            break
        fi
        if _run_hc_server_command "$_deadline" && python3 -c 'import sys, time; sys.exit(0 if time.monotonic() <= float(sys.argv[1]) else 1)' "$_deadline"; then
            return 0
        fi
        _sleep_dur="$(python3 -c '
import sys, time
rem = float(sys.argv[1]) - time.monotonic()
if rem <= 0:
    sys.exit(1)
print(f"{min(0.25, rem):.3f}")
' "$_deadline" 2>/dev/null)" || break
        sleep "$_sleep_dur" &
        _WAIT_PID=$!
        wait "$_WAIT_PID" 2>/dev/null || true
        _WAIT_PID=""
    done
    echo "herdr-remote-entrypoint: herdr-core server did not become ready within 10s" >&2
    _dump_core_log
    exit 1
}

# --- Start herdr-core server -----------------------------------------------
echo "herdr-remote-entrypoint: starting herdr-core server (user=$(id -un) uid=$(id -u) gid=$(id -g) session=${HC_SESSION} cwd=$(pwd))" >&2
if [ "${CODING_AGENT_WAIT_FOR_CORE_READY:-}" = 1 ]; then
    if ! _run_hc_server_command "" start; then
        echo "herdr-remote-entrypoint: hc server start did not return a valid readiness response" >&2
        _dump_core_log
        exit 1
    fi
    : > "${XDG_STATE_HOME}/herdr-core/.coding-agent-ready"
else
    _start_persistent_core
fi

echo "herdr-remote-entrypoint: herdr-core server ready" >&2

# --- Foreground health monitor loop ----------------------------------------
# Poll every 5s; allow up to 3 consecutive failures (15s grace) to survive
# transient `hc server restart`, then exit non-zero for Docker restart policy.
_failures=0
while :; do
    sleep 5 &
    _WAIT_PID=$!
    wait "$_WAIT_PID" 2>/dev/null || true
    _WAIT_PID=""
    if [ "$_SHUTTING_DOWN" -eq 1 ]; then
        exit 0
    fi
    if _run_hc_server_command; then
        if [ "$_failures" -gt 0 ]; then
            echo "herdr-remote-entrypoint: herdr-core server recovered after ${_failures} failed probe(s)" >&2
        fi
        _failures=0
    else
        _failures=$((_failures + 1))
        echo "herdr-remote-entrypoint: warning: health probe failed (${_failures}/3)" >&2
        if [ "$_failures" -ge 3 ]; then
            echo "herdr-remote-entrypoint: herdr-core server unhealthy for 3 consecutive probes (15s grace exceeded); exiting non-zero" >&2
            _dump_core_log
            exit 1
        fi
    fi
done
