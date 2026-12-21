#!/usr/bin/env bash
#
# Run this image as a persistent herdr-core (hc) machine without sshd.
# Clients connect via `hc machine add --name <name> --via 'docker exec -i ... sh -c'`
# (or across hosts via `docker -H ssh://<host> exec -i ... sh -c`).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SCRIPT_PATH="${SCRIPT_DIR}/$(basename "${BASH_SOURCE[0]}")"

ORIG_ARGV=("$@")

IMAGE="${IMAGE:-codeing-agent-devcontainer:standalone}"
NAME="${HERDR_MACHINE_NAME:-herdr-machine}"
MACHINE_NAME="${HERDR_MACHINE_ALIAS:-}"
STATE_VOLUME="${HERDR_MACHINE_STATE_VOLUME:-}"
EXPLICIT_STATE_VOLUME=false
if [ -n "${HERDR_MACHINE_STATE_VOLUME:-}" ]; then
  EXPLICIT_STATE_VOLUME=true
fi
NVIM_DATA_VOLUME="${HERDR_MACHINE_NVIM_DATA_VOLUME:-}"
NVIM_STATE_VOLUME="${HERDR_MACHINE_NVIM_STATE_VOLUME:-}"
NVIM_CACHE_VOLUME="${HERDR_MACHINE_NVIM_CACHE_VOLUME:-}"
MACHINE_HOSTNAME="${HERDR_MACHINE_HOSTNAME:-$(hostname 2>/dev/null || true)}"
LOCK_TIMEOUT="${HERDR_MACHINE_LOCK_TIMEOUT:-30}"

# Keep in sync with coding-agent() in scripts/coding-agent.zsh so the persistent
# machine reuses the same opencode/claude/codex/agent settings as local runs.
AGENT_VOLUMES=(
  "vscocde-golang-devcontainer:/root/go"
  "opencode_setting:/root/.local"
  "claude_setting:/root/.claude_setting"
  "codex_setting:/root/.codex"
  "agent_setting:/root/.agents"
  "opencode_config:/root/.config/opencode"
)

# File descriptors currently held as kernel flock(2) locks by THIS shell process.
HELD_LOCK_FDS=()
if [ -n "${_HERDR_MACHINE_LOCK_FDS:-}" ]; then
  read -r -a HELD_LOCK_FDS <<<"${_HERDR_MACHINE_LOCK_FDS}"
fi

usage() {
  cat <<'EOF'
Usage: herdr-machine.sh <command> [options]

Commands:
  start     Create and start the persistent herdr-core (hc) machine container.
  stop      Gracefully stop and remove the container (state volume is kept).
  status    Show the container and herdr-core server status.
  logs      Follow the container logs.
  shell     Open an interactive shell inside the container.
  help      Show this help.

start options:
  --name NAME              Container name (default: herdr-machine).
  --machine-name NAME      hc machine name shown in --via example (default: --name).
                           Must match ^[a-z0-9][a-z0-9_-]{0,31}$ and not ^t[0-9]+$.
  --hostname NAME          Container hostname (default: the host's hostname).
  --network NETWORK        Docker network to connect. Repeatable; first is
                           primary (passed to docker run --network), rest are
                           attached via docker network connect.
  --host-network           Use host network (mutually exclusive with --network).
  --workspace DIR          Mount DIR under /workspaces/<basename>. Repeatable.
                           Default: the current directory.
  --image IMAGE            Image to run (default: codeing-agent-devcontainer:standalone).
  --build                  Rebuild the image first via `make build-coding-agent`.
  --replace                Gracefully stop and replace an existing container.
  --fresh                  Replace the container and delete its dedicated core-state
                           volume (shared opencode/neovim/agent volumes are never deleted).
  --no-state               Do not create, mount, or delete any state volume.
                           Cannot be combined with --fresh (exits 2).
  --no-agent-volumes       Do not share coding-agent()'s settings volumes.
  --docker-socket          Mount the host Docker socket into the container.

stop options:
  --name NAME              Container name (default: herdr-machine).
  --fresh                  Also delete the dedicated herdr-core state volume
                           (verified by machine ownership labels; shared volumes
                           are never deleted).

All commands accept --name NAME to address a container other than herdr-machine.

Environment variables:
  IMAGE, HERDR_MACHINE_NAME, HERDR_MACHINE_ALIAS, HERDR_MACHINE_HOSTNAME,
  HERDR_MACHINE_STATE_VOLUME, HERDR_MACHINE_NVIM_DATA_VOLUME,
  HERDR_MACHINE_NVIM_STATE_VOLUME, HERDR_MACHINE_NVIM_CACHE_VOLUME,
  HERDR_MACHINE_LOCK_TIMEOUT, CODING_AGENT_AS_HOST_USER
EOF
}

die() {
  printf 'herdr-machine: %s\n' "$*" >&2
  exit 1
}

die_usage() {
  printf 'herdr-machine: %s\n' "$*" >&2
  exit 2
}

# Execute external commands with all held lock FDs closed in the child process so
# no lingering child can keep holding our kernel flock(2) lock.
run_cmd() {
  if [ "${#HELD_LOCK_FDS[@]}" -eq 0 ]; then
    "$@"
    return $?
  fi
  local redir="" fd
  for fd in "${HELD_LOCK_FDS[@]}"; do
    redir+=" ${fd}>&-"
  done
  eval '"$@"' "$redir"
}

require_prereqs() {
  command -v docker >/dev/null 2>&1 || die "docker is required"
  command -v python3 >/dev/null 2>&1 || die "python3 is required"
}

is_truthy() {
  case "${1:-}" in
    true|1|yes|TRUE|YES|True|Yes) return 0 ;;
    *) return 1 ;;
  esac
}

validate_hc_machine_name() {
  local mname="$1"
  if [[ ! "$mname" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; then
    die "invalid hc machine name '${mname}' (must match ^[a-z0-9][a-z0-9_-]{0,31}\$; use --machine-name to set a valid alias)"
  fi
  if [[ "$mname" =~ ^t[0-9]+$ ]]; then
    die "invalid hc machine name '${mname}' (reserved terminal address pattern ^t[0-9]+\$; use --machine-name to set a valid alias)"
  fi
}

# Cross-platform monotonic-clock timeout wrapper (no GNU timeout dependency).
# Usage: run_with_timeout [--deadline <mono_float>] --call-timeout <sec> -- <cmd...>
# Returns 124 on timeout (including if deadline already expired before Popen or if SIGTERM was sent).
run_with_timeout() {
  local deadline=""
  local call_timeout=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --deadline)
        deadline="$2"
        shift 2
        ;;
      --call-timeout)
        call_timeout="$2"
        shift 2
        ;;
      --)
        shift
        break
        ;;
      *)
        die "internal error: unknown run_with_timeout arg: $1"
        ;;
    esac
  done
  [ -n "$call_timeout" ] || die "internal error: --call-timeout required"
  [ "$#" -gt 0 ] || die "internal error: command required for run_with_timeout"

  run_cmd python3 - "$deadline" "$call_timeout" "$@" <<'PY'
import os
import signal
import subprocess
import sys
import time

deadline_arg = sys.argv[1]
call_timeout = float(sys.argv[2])
cmd = sys.argv[3:]

now = time.monotonic()
effective_end = now + call_timeout
if deadline_arg:
    hard_deadline = float(deadline_arg)
    if hard_deadline < effective_end:
        effective_end = hard_deadline

# Re-check immediately before spawning child.
now = time.monotonic()
if now >= effective_end:
    sys.exit(124)

remaining = effective_end - now
grace = min(0.5, remaining * 0.25)
term_at = max(now, effective_end - grace)

proc = subprocess.Popen(
    cmd,
    start_new_session=True,
    close_fds=True,
)

timed_out = False
try:
    wait_term = max(0.0, term_at - time.monotonic())
    rc = proc.wait(timeout=wait_term)
    sys.exit(rc)
except subprocess.TimeoutExpired:
    timed_out = True
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
    kill_wait = max(0.0, effective_end - time.monotonic())
    try:
        proc.wait(timeout=kill_wait)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()
    sys.exit(124)
PY
}

# Validate `hc server status --json` payload strictly.
validate_hc_status_json() {
  run_cmd python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if not isinstance(data, dict):
    sys.exit(1)
if "error" in data:
    sys.exit(1)
pid = data.get("pid")
ver = data.get("version")
if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0:
    sys.exit(1)
if not isinstance(ver, str) or not ver.strip():
    sys.exit(1)
sys.exit(0)
' 2>/dev/null
}

# --- Per-UID 0700 private lock directory & safe O_NOFOLLOW kernel flock(2) -
lock_dir_path() {
  local uid
  uid="$(id -u)"
  if [ -n "${HERDR_MACHINE_LOCK_DIR:-}" ]; then
    printf '%s' "$HERDR_MACHINE_LOCK_DIR"
  elif [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "${XDG_RUNTIME_DIR}" ] && [ -w "${XDG_RUNTIME_DIR}" ]; then
    printf '%s/herdr-machine-locks' "${XDG_RUNTIME_DIR}"
  else
    printf '/tmp/herdr-machine-locks-%s' "${uid}"
  fi
}

encode_lock_key() {
  run_cmd python3 -c 'import sys; print(sys.argv[1].encode("utf-8").hex())' "$1"
}

# Acquire the machine lock (FD 9) in THIS shell process using O_NOFOLLOW + dir_fd +
# fstat UID verification BEFORE fchmod, then kernel flock(2) + os.execve so THIS
# shell process holds FD 9 directly (interoperable with OS flock(1)).
acquire_machine_lock() {
  if [ "${_HERDR_MACHINE_LOCK_STAGE:-}" = "machine" ] || [ "${_HERDR_MACHINE_LOCK_STAGE:-}" = "volumes" ]; then
    return 0
  fi

  local ldir enc fname
  ldir="$(lock_dir_path)"
  enc="$(encode_lock_key "$NAME")"
  fname="machine-${enc}.lock"

  exec python3 - "$ldir" "$fname" "$LOCK_TIMEOUT" "$SCRIPT_PATH" "${ORIG_ARGV[@]}" <<'PY'
import fcntl
import os
import stat
import sys
import time

ldir = sys.argv[1]
fname = sys.argv[2]
timeout = float(sys.argv[3])
script = sys.argv[4]
argv = sys.argv[5:]

my_uid = os.getuid()
try:
    os.mkdir(ldir, 0o700)
except FileExistsError:
    pass
except OSError as exc:
    sys.stderr.write(f"herdr-machine: failed to create lock directory {ldir}: {exc}\n")
    sys.exit(1)

dir_flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_DIRECTORY", 0)
try:
    dir_fd = os.open(ldir, dir_flags)
except OSError as exc:
    sys.stderr.write(f"herdr-machine: refusing to open lock directory {ldir}: {exc}\n")
    sys.exit(1)

try:
    dst = os.fstat(dir_fd)
    if not stat.S_ISDIR(dst.st_mode):
        sys.stderr.write(f"herdr-machine: lock path is not a directory: {ldir}\n")
        sys.exit(1)
    if dst.st_uid != my_uid:
        sys.stderr.write(f"herdr-machine: lock directory {ldir} is owned by UID {dst.st_uid}, expected {my_uid}\n")
        sys.exit(1)
    os.fchmod(dir_fd, 0o700)

    file_flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
    try:
        fd = os.open(fname, file_flags, 0o600, dir_fd=dir_fd)
    except OSError as exc:
        sys.stderr.write(f"herdr-machine: refusing to open lock file {ldir}/{fname}: {exc}\n")
        sys.exit(1)
finally:
    os.close(dir_fd)

fst = os.fstat(fd)
if not stat.S_ISREG(fst.st_mode) or fst.st_uid != my_uid:
    os.close(fd)
    sys.stderr.write(f"herdr-machine: lock file {ldir}/{fname} is not a regular file owned by UID {my_uid}\n")
    sys.exit(1)

deadline = time.monotonic() + timeout
while True:
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except BlockingIOError:
        if time.monotonic() >= deadline:
            os.close(fd)
            sys.stderr.write(f"herdr-machine: timed out after {timeout:g}s waiting for machine lock: {ldir}/{fname}\n")
            sys.exit(1)
        time.sleep(0.05)

if fd != 9:
    os.dup2(fd, 9)
    os.close(fd)
os.set_inheritable(9, True)
env = os.environ.copy()
env["_HERDR_MACHINE_LOCK_STAGE"] = "machine"
env["_HERDR_MACHINE_LOCK_FDS"] = "9"
os.execve(script, [script] + argv, env)
PY
}

# Acquire volume locks in strict lexicographical order on FDs 10, 11, ...
# Must be called AFTER acquire_machine_lock; keeps FD 9 open across execve.
acquire_volume_locks() {
  if [ "$#" -eq 0 ]; then
    return 0
  fi

  local -a sorted_vols=()
  local sorted_out="" v
  sorted_out="$(run_cmd python3 -c 'import sys; print("\n".join(sorted(set(x for x in sys.argv[1:] if x))))' "$@")" \
    || die "failed to sort volume lock candidates"
  while IFS= read -r v; do
    [ -n "$v" ] && sorted_vols+=("$v")
  done <<<"$sorted_out"

  if [ "${#sorted_vols[@]}" -eq 0 ]; then
    return 0
  fi

  local expected_joined
  expected_joined="$(printf '%s\n' "${sorted_vols[@]}")"
  if [ "${_HERDR_MACHINE_LOCK_STAGE:-}" = "volumes" ] && [ "${_HERDR_MACHINE_LOCKED_VOLS:-}" = "$expected_joined" ]; then
    return 0
  fi

  local ldir
  ldir="$(lock_dir_path)"
  local -a lock_names=()
  local enc
  for v in "${sorted_vols[@]}"; do
    enc="$(encode_lock_key "$v")"
    lock_names+=("volume-${enc}.lock")
  done

  # Intentionally inherit FD 9 so machine lock stays held uninterrupted across execve.
  exec python3 - "$ldir" "$LOCK_TIMEOUT" "$SCRIPT_PATH" "$expected_joined" "${#lock_names[@]}" "${lock_names[@]}" "${ORIG_ARGV[@]}" <<'PY'
import fcntl
import os
import stat
import sys
import time

ldir = sys.argv[1]
timeout = float(sys.argv[2])
script = sys.argv[3]
joined_vols = sys.argv[4]
n_locks = int(sys.argv[5])
lock_names = sys.argv[6:6 + n_locks]
argv = sys.argv[6 + n_locks:]

my_uid = os.getuid()
try:
    os.mkdir(ldir, 0o700)
except FileExistsError:
    pass
except OSError as exc:
    sys.stderr.write(f"herdr-machine: failed to create lock directory {ldir}: {exc}\n")
    sys.exit(1)

dir_flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_DIRECTORY", 0)
try:
    dir_fd = os.open(ldir, dir_flags)
except OSError as exc:
    sys.stderr.write(f"herdr-machine: refusing to open lock directory {ldir}: {exc}\n")
    sys.exit(1)

os.set_inheritable(9, True)
held_fds = [9]

try:
    dst = os.fstat(dir_fd)
    if not stat.S_ISDIR(dst.st_mode) or dst.st_uid != my_uid:
        sys.stderr.write(f"herdr-machine: lock directory {ldir} is not a directory owned by UID {my_uid}\n")
        sys.exit(1)
    os.fchmod(dir_fd, 0o700)

    file_flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
    for idx, fname in enumerate(lock_names):
        target_fd = 10 + idx
        try:
            fd = os.open(fname, file_flags, 0o600, dir_fd=dir_fd)
        except OSError as exc:
            sys.stderr.write(f"herdr-machine: refusing to open volume lock file {ldir}/{fname}: {exc}\n")
            sys.exit(1)
        fst = os.fstat(fd)
        if not stat.S_ISREG(fst.st_mode) or fst.st_uid != my_uid:
            os.close(fd)
            sys.stderr.write(f"herdr-machine: volume lock file {ldir}/{fname} is not a regular file owned by UID {my_uid}\n")
            sys.exit(1)
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    os.close(fd)
                    sys.stderr.write(f"herdr-machine: timed out after {timeout:g}s waiting for volume lock: {ldir}/{fname}\n")
                    sys.exit(1)
                time.sleep(0.05)
        if fd != target_fd:
            os.dup2(fd, target_fd)
            os.close(fd)
        os.set_inheritable(target_fd, True)
        held_fds.append(target_fd)
finally:
    os.close(dir_fd)

env = os.environ.copy()
env["_HERDR_MACHINE_LOCK_STAGE"] = "volumes"
env["_HERDR_MACHINE_LOCKED_VOLS"] = joined_vols
env["_HERDR_MACHINE_LOCK_FDS"] = " ".join(str(x) for x in held_fds)
os.execve(script, [script] + argv, env)
PY
}

# Distinguish confirmed container non-existence (returns 1) from Docker daemon/query errors (dies).
container_exists() {
  local err="" rc=0
  set +e
  err="$(run_cmd docker inspect --type container "$NAME" 2>&1 >/dev/null)"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    return 0
  fi
  if printf '%s' "$err" | run_cmd grep -qiE 'No such (object|container)'; then
    return 1
  fi
  die "failed to inspect container '${NAME}': ${err:-exit ${rc}}"
}

# Distinguish confirmed volume non-existence (returns 1) from Docker daemon/query errors (dies).
volume_exists_strict() {
  local vol="$1"
  local err="" rc=0
  set +e
  err="$(run_cmd docker volume inspect "$vol" 2>&1 >/dev/null)"
  rc=$?
  set -e
  if [ "$rc" -eq 0 ]; then
    return 0
  fi
  if printf '%s' "$err" | run_cmd grep -qiE 'No such volume'; then
    return 1
  fi
  die "failed to inspect volume '${vol}': ${err:-exit ${rc}}"
}

container_running() {
  local out="" rc=0
  set +e
  out="$(run_with_timeout --call-timeout 5.0 -- docker inspect --type container -f '{{.State.Running}}' "$NAME" 2>&1)"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    if printf '%s' "$out" | run_cmd grep -qiE 'No such (object|container)'; then
      return 1
    fi
    die "failed or timed out inspecting running state of container '${NAME}': ${out:-exit ${rc}}"
  fi
  case "$out" in
    true) return 0 ;;
    false) return 1 ;;
    *) die "unexpected running state for container '${NAME}': ${out}" ;;
  esac
}

resolve_volumes() {
  [ -n "$STATE_VOLUME" ] || STATE_VOLUME="${NAME}-core-state"
  [ -n "$NVIM_DATA_VOLUME" ] || NVIM_DATA_VOLUME="opencode_nvim_data"
  [ -n "$NVIM_STATE_VOLUME" ] || NVIM_STATE_VOLUME="opencode_nvim_state"
  [ -n "$NVIM_CACHE_VOLUME" ] || NVIM_CACHE_VOLUME="opencode_nvim_cache"
}

# Dynamic deny-list of shared volumes that MUST NEVER be used as or deleted as a machine core-state volume.
is_shared_volume() {
  local vol="$1"
  local shared
  for shared in \
    "opencode_nvim_data" \
    "opencode_nvim_state" \
    "opencode_nvim_cache" \
    "$NVIM_DATA_VOLUME" \
    "$NVIM_STATE_VOLUME" \
    "$NVIM_CACHE_VOLUME"; do
    if [ "$vol" = "$shared" ]; then
      return 0
    fi
  done
  local entry vname
  for entry in "${AGENT_VOLUMES[@]}"; do
    vname="${entry%%:*}"
    if [ "$vol" = "$vname" ]; then
      return 0
    fi
  done
  return 1
}

# Inspect the actual named volume currently mounted at /opt/nvim-state/herdr-core on container $NAME.
# Fails hard (dies) on Docker inspect failure or malformed JSON so transient daemon errors
# are never misread as "no mount".
get_container_core_state_volume() {
  if ! container_exists; then
    return 0
  fi
  local mounts_json="" rc=0
  set +e
  mounts_json="$(run_cmd docker inspect --type container --format '{{json .Mounts}}' "$NAME" 2>&1)"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    die "failed to inspect mounts for container '${NAME}': ${mounts_json}"
  fi
  local parsed=""
  set +e
  parsed="$(printf '%s' "$mounts_json" | run_cmd python3 -c '
import json, sys
try:
    mounts = json.load(sys.stdin)
except Exception as exc:
    sys.stderr.write(f"invalid JSON from docker inspect Mounts: {exc}\n")
    sys.exit(1)
if not isinstance(mounts, list):
    sys.stderr.write("docker inspect Mounts did not return a JSON array\n")
    sys.exit(1)
for m in mounts:
    if not isinstance(m, dict):
        sys.stderr.write("invalid mount entry in docker inspect Mounts\n")
        sys.exit(1)
    if m.get("Destination") == "/opt/nvim-state/herdr-core" and m.get("Type") == "volume":
        name = m.get("Name")
        if not isinstance(name, str) or not name:
            sys.stderr.write("volume mount at /opt/nvim-state/herdr-core missing Name\n")
            sys.exit(1)
        print(name)
        break
')"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    die "failed to parse mounts for container '${NAME}'"
  fi
  printf '%s' "$parsed"
}

# Non-destructive validation of a candidate core-state volume:
# 1. Must not be in dynamic shared deny-list.
# 2. If it already exists (confirmed via volume_exists_strict):
#    a) Must carry BOTH labels: herdr.machine.name=$NAME and herdr.machine.role=core-state.
#    b) Must not be mounted by any container other than $NAME (query errors fail hard).
validate_candidate_volume() {
  local vol="$1"
  [ -n "$vol" ] || die "empty state volume name"

  if is_shared_volume "$vol"; then
    die "refusing to use or remove shared volume as herdr-core state volume: ${vol}"
  fi

  if ! volume_exists_strict "$vol"; then
    return 0
  fi

  local labels_json="" rc=0
  set +e
  labels_json="$(run_cmd docker volume inspect --format '{{json .Labels}}' "$vol" 2>&1)"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    die "failed to inspect labels for volume '${vol}': ${labels_json}"
  fi
  if ! printf '%s' "$labels_json" | run_cmd python3 -c '
import json, sys
expected_name = sys.argv[1]
try:
    labels = json.load(sys.stdin)
except Exception:
    sys.exit(1)
if not isinstance(labels, dict):
    sys.exit(1)
if labels.get("herdr.machine.name") != expected_name:
    sys.exit(1)
if labels.get("herdr.machine.role") != "core-state":
    sys.exit(1)
sys.exit(0)
' "$NAME"; then
    die "volume '${vol}' does not carry required ownership labels (herdr.machine.name=${NAME}, herdr.machine.role=core-state); refusing to mount or delete"
  fi

  local ps_out="" ps_rc=0
  set +e
  ps_out="$(run_cmd docker ps -a --filter "volume=${vol}" --format '{{.Names}}' 2>&1)"
  ps_rc=$?
  set -e
  if [ "$ps_rc" -ne 0 ]; then
    die "failed to query containers mounting volume '${vol}': ${ps_out}"
  fi

  local other_containers="" cname
  while IFS= read -r cname; do
    [ -z "$cname" ] && continue
    if [ "$cname" != "$NAME" ]; then
      if [ -n "$other_containers" ]; then
        other_containers+=", ${cname}"
      else
        other_containers="${cname}"
      fi
    fi
  done <<<"$ps_out"

  if [ -n "$other_containers" ]; then
    die "volume '${vol}' is currently mounted by other container(s): ${other_containers}; refusing to mount or delete"
  fi

  return 0
}

# List volumes matching both ownership labels for machine $NAME (fails hard on Docker error).
find_labeled_state_volumes() {
  local out="" rc=0
  set +e
  out="$(run_cmd docker volume ls -q \
    --filter "label=herdr.machine.name=${NAME}" \
    --filter "label=herdr.machine.role=core-state" 2>&1)"
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    die "failed to list labeled state volumes for '${NAME}': ${out}"
  fi
  printf '%s\n' "$out"
}

# Gracefully stop container with bounded timeouts (allowing hc server stop via SIGTERM trap) before removal.
# Refuses to force-remove if graceful stop fails/times out while container is still running.
stop_and_remove_container() {
  if ! container_exists; then
    return 0
  fi
  if container_running; then
    local stop_err="" stop_rc=0
    set +e
    stop_err="$(run_with_timeout --call-timeout 15.0 -- docker stop -t 10 "$NAME" 2>&1 >/dev/null)"
    stop_rc=$?
    set -e
    if [ "$stop_rc" -ne 0 ]; then
      if container_exists && container_running; then
        die "graceful stop failed or timed out for container '${NAME}' (rc=${stop_rc}: ${stop_err}); refusing to force-remove while still running"
      fi
    fi
  fi
  if container_exists; then
    run_with_timeout --call-timeout 10.0 -- docker rm -f "$NAME" >/dev/null \
      || die "failed or timed out removing container '${NAME}'"
  fi
}

# Pure status-returning helper (NEVER calls exit 0).
# Removes all specified validated volumes; returns 0 on success (including 0 volumes),
# returns 1 immediately if any `docker volume rm` fails.
cleanup_machine_state_volumes() {
  local -a vols=("$@")
  if [ "${#vols[@]}" -eq 0 ]; then
    return 0
  fi
  local -a unique_vols=()
  local sorted_out="" v
  if ! sorted_out="$(run_cmd python3 -c 'import sys; print("\n".join(sorted(set(x for x in sys.argv[1:] if x))))' "${vols[@]}")"; then
    printf 'herdr-machine: failed to sort state volumes for cleanup\n' >&2
    return 1
  fi
  while IFS= read -r v; do
    [ -n "$v" ] && unique_vols+=("$v")
  done <<<"$sorted_out"

  local rc=0
  for v in "${unique_vols[@]}"; do
    if volume_exists_strict "$v"; then
      if ! run_with_timeout --call-timeout 15.0 -- docker volume rm "$v" >/dev/null; then
        printf 'herdr-machine: failed to remove state volume: %s\n' "$v" >&2
        rc=1
      fi
    fi
  done
  return "$rc"
}

# Unified docker exec arguments for start probe, status, shell, and --via output.
# Sets global array EXEC_ARGS and prints nothing.
# Optional args: $1 = mode ("use_detected" | "explicit"), $2 = use_host_user ("true"|"false"),
#                $3 = host_user, $4 = host_home
EXEC_ARGS=()
container_exec_args() {
  local mode="${1:-use_detected}"
  local use_hu="${2:-false}"
  local h_user="${3:-coding-agent}"
  local h_home="${4:-/home/coding-agent}"

  if [ "$mode" = "use_detected" ]; then
    local env_json detected
    env_json="$(run_cmd docker inspect --format '{{json .Config.Env}}' "$NAME" 2>/dev/null || echo '[]')"
    detected="$(printf '%s' "$env_json" | run_cmd python3 -c '
import json, sys
try:
    env_list = json.load(sys.stdin)
except Exception:
    env_list = []
env = {}
if isinstance(env_list, list):
    for item in env_list:
        if isinstance(item, str) and "=" in item:
            k, v = item.split("=", 1)
            env[k] = v
hu = env.get("CODING_AGENT_AS_HOST_USER", "")
is_hu = hu in ("true", "1", "yes", "TRUE", "YES", "True", "Yes")
user = env.get("HOST_USER", "coding-agent") or "coding-agent"
home = env.get("HOST_HOME") or f"/home/{user}"
print("true" if is_hu else "false")
print(user)
print(home)
')"
    {
      IFS= read -r use_hu || true
      IFS= read -r h_user || true
      IFS= read -r h_home || true
    } <<<"$detected"
  fi

  EXEC_ARGS=()
  if [ "$use_hu" = "true" ]; then
    EXEC_ARGS+=(-u "$h_user" -e "HOME=${h_home}")
  fi
  EXEC_ARGS+=(
    -e "XDG_CONFIG_HOME=/opt"
    -e "XDG_STATE_HOME=/opt/nvim-state"
    -e "HC_SESSION=default"
    -e "HC_SOCKET="
    -e "XDG_RUNTIME_DIR="
  )
}

# Format a shell-safe `--via` string from prefix args + EXEC_ARGS + container + sh -c.
format_via_command() {
  run_cmd python3 -c '
import shlex, sys
inner = " ".join(shlex.quote(arg) for arg in sys.argv[1:])
print(shlex.quote(inner))
' "$@"
}

host_hint() {
  local address=""
  if command -v ipconfig >/dev/null 2>&1; then
    address="$(run_cmd ipconfig getifaddr en0 2>/dev/null || true)"
  fi
  if [ -z "$address" ] && command -v hostname >/dev/null 2>&1; then
    address="$(run_cmd hostname -I 2>/dev/null | run_cmd awk '{print $1}')"
  fi
  if [ -z "$address" ]; then
    address="$(run_cmd hostname 2>/dev/null || printf 'localhost')"
  fi
  printf '%s' "$address"
}

start() {
  local build=false
  local replace=false
  local fresh=false
  local persist_state=true
  local agent_volumes=true
  local docker_socket=false
  local -a workspaces=()
  local -a networks=()
  local host_network=false
  local -a run_args=()
  local -a env_names=(
    GIT_USER_NAME
    GIT_USER_EMAIL
    GIT_ACCOUNT
    GIT_TOKEN
    GH_TOKEN
    GITLAB_TOKEN
    GITLAB_HOST
    AWS_BEARER_TOKEN_BEDROCK
    AZURE_OPENAI_API_KEY
    AZURE_COGNITIVE_SERVICES_RESOURCE_NAME
    NCHC_VERTEX_KEY
    NCHC_RAP_KEY
  )

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die_usage "--name requires a value"
        NAME=$2
        shift 2
        ;;
      --machine-name)
        [ "$#" -ge 2 ] || die_usage "--machine-name requires a value"
        MACHINE_NAME=$2
        shift 2
        ;;
      --hostname)
        [ "$#" -ge 2 ] || die_usage "--hostname requires a value"
        MACHINE_HOSTNAME=$2
        shift 2
        ;;
      --workspace)
        [ "$#" -ge 2 ] || die_usage "--workspace requires a path"
        workspaces+=("$2")
        shift 2
        ;;
      --image)
        [ "$#" -ge 2 ] || die_usage "--image requires a value"
        IMAGE=$2
        shift 2
        ;;
      --build)
        build=true
        shift
        ;;
      --replace)
        replace=true
        shift
        ;;
      --fresh)
        fresh=true
        replace=true
        shift
        ;;
      --no-state)
        persist_state=false
        shift
        ;;
      --no-agent-volumes)
        agent_volumes=false
        shift
        ;;
      --docker-socket)
        docker_socket=true
        shift
        ;;
      --network)
        [ "$#" -ge 2 ] || die_usage "--network requires a network name"
        [ -n "$2" ] || die_usage "--network requires a network name"
        if [ "$host_network" = true ]; then
          die_usage "--host-network and --network are mutually exclusive"
        fi
        networks+=("$2")
        shift 2
        ;;
      --host-network)
        if [ "${#networks[@]}" -gt 0 ]; then
          die_usage "--host-network and --network are mutually exclusive"
        fi
        host_network=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die_usage "unknown start option: $1"
        ;;
    esac
  done

  if [ "$persist_state" = false ] && [ "$fresh" = true ]; then
    die_usage "--no-state and --fresh cannot be combined"
  fi

  [ -n "$NAME" ] || die_usage "--name must not be empty"
  if [ -z "$MACHINE_NAME" ]; then
    MACHINE_NAME="$NAME"
  fi

  require_prereqs
  resolve_volumes
  validate_hc_machine_name "$MACHINE_NAME"

  # --- Host-user mapping validation (reject UID/GID 0 on host side) ---------
  local use_host_user=false
  if is_truthy "${CODING_AGENT_AS_HOST_USER:-}"; then
    use_host_user=true
  fi
  local host_user="coding-agent"
  local host_home="/home/$host_user"
  local host_uid="" host_gid="" host_docker_gid=""
  local -a host_env_args=()
  if [ "$use_host_user" = true ]; then
    host_uid="$(id -u)"
    host_gid="$(id -g)"
    if [ "$host_uid" = "0" ] || [ "$host_gid" = "0" ]; then
      die "CODING_AGENT_AS_HOST_USER=true cannot be used when running as root (uid=${host_uid}, gid=${host_gid})"
    fi
    if [ -S /var/run/docker.sock ]; then
      host_docker_gid="$(stat -c %g /var/run/docker.sock 2>/dev/null || stat -f %g /var/run/docker.sock 2>/dev/null || echo "")"
    fi
    host_env_args=(
      -e CODING_AGENT_AS_HOST_USER=true
      -e HOST_UID="$host_uid"
      -e HOST_GID="$host_gid"
      -e HOST_USER="$host_user"
      -e HOST_HOME="$host_home"
      -e HOME="$host_home"
    )
    if [ -n "$host_docker_gid" ]; then
      host_env_args+=(-e HOST_DOCKER_GID="$host_docker_gid")
    fi
  fi

  # Validate workspace mounts before any build or container changes.
  if [ "${#workspaces[@]}" -eq 0 ]; then
    workspaces=("$PWD")
  fi
  local -a workspace_mounts=()
  local first_workspace=""
  local workspace
  local -a seen_names=()
  for workspace in "${workspaces[@]}"; do
    [ -d "$workspace" ] || die "workspace directory not found: ${workspace}"
    local absolute base existing
    absolute="$(cd "$workspace" && pwd)"
    base="$(basename "$absolute")"
    for existing in "${seen_names[@]}"; do
      [ "$existing" != "$base" ] || die "duplicate workspace basename: ${base}"
    done
    seen_names+=("$base")
    workspace_mounts+=(-v "${absolute}:/workspaces/${base}")
    if [ -z "$first_workspace" ]; then
      first_workspace="/workspaces/${base}"
    fi
  done

  # Build image (only on first entry before lock re-exec to avoid rebuilding twice).
  if [ "$build" = true ] && [ -z "${_HERDR_MACHINE_LOCK_STAGE:-}" ]; then
    ( cd "$ROOT_DIR" && run_cmd make build-coding-agent CODING_AGENT_IMAGE="$IMAGE" )
  fi

  # --- Image preflight BEFORE taking down any existing container ------------
  run_cmd docker image inspect "$IMAGE" >/dev/null 2>&1 \
    || die "image not found: ${IMAGE} (run with --build)"

  if ! run_cmd docker run --rm --entrypoint /bin/sh "$IMAGE" -c '[ -x /usr/local/bin/hc ]'; then
    die "image does not contain executable /usr/local/bin/hc: ${IMAGE} (rebuild with INSTALL_HERDR=true)"
  fi

  # --- Lock acquisition: machine lock first, then sorted volume locks -------
  acquire_machine_lock

  local existing_vol=""
  existing_vol="$(get_container_core_state_volume)"
  local -a lock_vols=()
  if [ -n "$existing_vol" ]; then
    lock_vols+=("$existing_vol")
  fi
  if [ "$persist_state" = true ]; then
    lock_vols+=("$STATE_VOLUME")
  fi
  if [ "${#lock_vols[@]}" -gt 0 ]; then
    acquire_volume_locks "${lock_vols[@]}"
  fi

  # --- Non-destructive preflight inside all locks (live docker inspect) -----
  if container_exists && [ "$replace" != true ]; then
    die "container already exists: ${NAME} (use --replace or --fresh)"
  fi

  # Re-read live mount A under locks.
  existing_vol="$(get_container_core_state_volume)"
  local -a volumes_to_delete=()

  # Validate existing mount A (for BOTH --replace and --fresh) and target B (when persist_state=true)
  # BEFORE stopping/removing any container or deleting any volume.
  if [ -n "$existing_vol" ]; then
    validate_candidate_volume "$existing_vol"
    if [ "$fresh" = true ]; then
      volumes_to_delete+=("$existing_vol")
    fi
  fi
  if [ "$persist_state" = true ]; then
    validate_candidate_volume "$STATE_VOLUME"
    if [ "$fresh" = true ] && volume_exists_strict "$STATE_VOLUME"; then
      volumes_to_delete+=("$STATE_VOLUME")
    fi
  fi

  # --- Destructive phase (only reached after ALL preflight checks passed) ---
  if container_exists; then
    stop_and_remove_container
  fi

  if [ "$fresh" = true ]; then
    cleanup_machine_state_volumes "${volumes_to_delete[@]}" || exit 1
  fi

  if [ "$persist_state" = true ]; then
    if ! volume_exists_strict "$STATE_VOLUME"; then
      run_cmd docker volume create \
        --label "herdr.machine.name=${NAME}" \
        --label "herdr.machine.role=core-state" \
        "$STATE_VOLUME" >/dev/null
    fi
  fi

  run_args=(
    docker run -d
    --init
    --name "$NAME"
    --hostname "${MACHINE_HOSTNAME:-$NAME}"
    --restart unless-stopped
    --entrypoint /usr/local/bin/herdr-remote-entrypoint
    -e "WORKSPACE_FOLDER=${first_workspace}"
    -e "HOST_PROJECT_PATH=$PWD"
    -e "CODING_AGENT_ZOMBIE_FIX=1"
    -e "HC_SESSION=default"
    -e "HC_SOCKET="
    -e "XDG_RUNTIME_DIR="
    -e "XDG_CONFIG_HOME=/opt"
    -e "XDG_STATE_HOME=/opt/nvim-state"
    -w "$first_workspace"
  )

  if [ "$host_network" = true ]; then
    run_args+=(--network host)
  elif [ "${#networks[@]}" -gt 0 ]; then
    run_args+=(--network "${networks[0]}")
  fi

  if [ "$use_host_user" = true ]; then
    run_args+=("${host_env_args[@]}")
  fi

  if [ "$persist_state" = true ]; then
    run_args+=(-v "${NVIM_DATA_VOLUME}:/opt/nvim-data")
    run_args+=(-v "${NVIM_STATE_VOLUME}:/opt/nvim-state")
    run_args+=(-v "${NVIM_CACHE_VOLUME}:/opt/nvim-cache")
    run_args+=(-v "${STATE_VOLUME}:/opt/nvim-state/herdr-core")
  fi

  if [ "$agent_volumes" = true ]; then
    if [ "$use_host_user" = true ]; then
      run_args+=(
        -v "vscocde-golang-devcontainer:${host_home}/go"
        -v "opencode_setting:${host_home}/.local"
        -v "claude_setting:${host_home}/.claude_setting"
        -v "codex_setting:${host_home}/.codex"
        -v "agent_setting:${host_home}/.agents"
        -v "opencode_config:${host_home}/.config/opencode"
      )
    else
      local agent_volume
      for agent_volume in "${AGENT_VOLUMES[@]}"; do
        run_args+=(-v "$agent_volume")
      done
    fi
  fi

  run_args+=("${workspace_mounts[@]}")
  if [ "$docker_socket" = true ]; then
    run_args+=(-v /var/run/docker.sock:/var/run/docker.sock)
  fi

  local env_name
  for env_name in "${env_names[@]}"; do
    if [ -n "${!env_name:-}" ]; then
      run_args+=(-e "$env_name")
    fi
  done

  run_args+=("$IMAGE")
  run_cmd "${run_args[@]}" >/dev/null

  # Attach additional networks if requested.
  if [ "$host_network" != true ] && [ "${#networks[@]}" -gt 1 ]; then
    local extra_network
    for extra_network in "${networks[@]:1}"; do
      if ! run_cmd docker network connect "$extra_network" "$NAME"; then
        run_cmd docker rm -f "$NAME" >/dev/null 2>&1 || true
        die "failed to connect to network: $extra_network"
      fi
    done
  fi

  # --- Readiness probe (20.0s monotonic total deadline, 3.0s per call) ------
  container_exec_args "explicit" "$use_host_user" "$host_user" "$host_home"
  local hard_deadline
  hard_deadline="$(run_cmd python3 -c 'import time; print(f"{time.monotonic() + 20.0:.6f}")')"
  local ready=false
  while :; do
    local run_state="" run_state_rc=0
    set +e
    run_state="$(run_with_timeout --deadline "$hard_deadline" --call-timeout 3.0 -- docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)"
    run_state_rc=$?
    set -e
    if [ "$run_state_rc" -eq 124 ]; then
      if ! run_cmd python3 -c 'import sys, time; sys.exit(0 if time.monotonic() < float(sys.argv[1]) else 1)' "$hard_deadline"; then
        break
      fi
      continue
    fi
    if [ "$run_state_rc" -ne 0 ] || [ "$run_state" != "true" ]; then
      break
    fi

    local probe_out="" probe_rc=0
    set +e
    probe_out="$(run_with_timeout --deadline "$hard_deadline" --call-timeout 3.0 -- docker exec "${EXEC_ARGS[@]}" "$NAME" /usr/local/bin/hc server status --json 2>/dev/null)"
    probe_rc=$?
    set -e
    if [ "$probe_rc" -eq 0 ] && [ -n "$probe_out" ] && printf '%s' "$probe_out" | validate_hc_status_json; then
      ready=true
      break
    fi
    if ! run_cmd python3 -c 'import sys, time; sys.exit(0 if time.monotonic() < float(sys.argv[1]) else 1)' "$hard_deadline"; then
      break
    fi
    run_cmd sleep 0.25
  done

  if [ "$ready" != true ]; then
    run_with_timeout --call-timeout 5.0 -- docker logs --tail 100 "$NAME" >&2 || true
    die "herdr-core server did not become ready within 20s"
  fi

  local hint network_display
  hint="$(host_hint)"
  if [ "$host_network" = true ]; then
    network_display="host"
  elif [ "${#networks[@]}" -gt 0 ]; then
    network_display="$(printf '%s, ' "${networks[@]}")"
    network_display="${network_display%, }"
  else
    network_display="bridge (default)"
  fi

  local local_via remote_via
  local_via="$(format_via_command docker exec -i "${EXEC_ARGS[@]}" "$NAME" sh -c)"
  remote_via="$(format_via_command docker -H "ssh://<user>@${hint}" exec -i "${EXEC_ARGS[@]}" "$NAME" sh -c)"

  cat <<EOF
Started herdr-core machine container: ${NAME}
Image:                                ${IMAGE}
Hostname:                             ${MACHINE_HOSTNAME:-$NAME}
hc machine name:                      ${MACHINE_NAME}
Networks:                             ${network_display}
Workspace:                            ${first_workspace}
Core state volume:                    $( [ "$persist_state" = true ] && printf '%s' "$STATE_VOLUME" || printf 'disabled (--no-state)' )
Opencode/Neovim volumes:              $( [ "$persist_state" = true ] && printf '%s, %s, %s' "$NVIM_DATA_VOLUME" "$NVIM_STATE_VOLUME" "$NVIM_CACHE_VOLUME" || printf 'disabled (--no-state)' )
Shared agent volumes:                 $( [ "$agent_volumes" = true ] && printf 'enabled' || printf 'disabled' )
User mapping:                         $( if [ "$use_host_user" = true ]; then printf 'host user %s (%s:%s) via gosu' "$host_user" "$host_uid" "$host_gid"; else printf 'root (CODING_AGENT_AS_HOST_USER not set)'; fi )

Connect from this host (local Docker daemon):
  hc machine add --name ${MACHINE_NAME} --via ${local_via}

Connect from another host over SSH Docker daemon access:
  hc machine add --name ${MACHINE_NAME} --via ${remote_via}
  (Note: <user>@${hint} must have permission to access the target Docker daemon.)

Verify with:
  hc machine ls
  hc ls --all
EOF
}

stop() {
  local fresh=false
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die_usage "--name requires a value"
        NAME=$2
        shift 2
        ;;
      --fresh)
        fresh=true
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die_usage "unknown stop option: $1"
        ;;
    esac
  done

  [ -n "$NAME" ] || die_usage "--name must not be empty"
  require_prereqs
  resolve_volumes

  acquire_machine_lock

  local -a candidate_vols=()
  if [ "$fresh" = true ]; then
    if container_exists; then
      local mounted_vol
      mounted_vol="$(get_container_core_state_volume)"
      if [ -n "$mounted_vol" ]; then
        candidate_vols+=("$mounted_vol")
      fi
    elif [ "$EXPLICIT_STATE_VOLUME" = true ]; then
      candidate_vols+=("$STATE_VOLUME")
    else
      local labeled_out="" v
      labeled_out="$(find_labeled_state_volumes)" || exit 1
      while IFS= read -r v; do
        [ -n "$v" ] && candidate_vols+=("$v")
      done <<<"$labeled_out"
    fi
    if [ "${#candidate_vols[@]}" -gt 0 ]; then
      acquire_volume_locks "${candidate_vols[@]}"
    fi
  fi

  # --- Non-destructive preflight inside all locks BEFORE stopping container -
  local -a volumes_to_delete=()
  if [ "$fresh" = true ]; then
    if container_exists; then
      local mounted_vol
      mounted_vol="$(get_container_core_state_volume)"
      if [ -n "$mounted_vol" ]; then
        validate_candidate_volume "$mounted_vol"
        volumes_to_delete+=("$mounted_vol")
      fi
    elif [ "$EXPLICIT_STATE_VOLUME" = true ]; then
      validate_candidate_volume "$STATE_VOLUME"
      if volume_exists_strict "$STATE_VOLUME"; then
        volumes_to_delete+=("$STATE_VOLUME")
      fi
    else
      local -a labeled=()
      local labeled_out="" v
      labeled_out="$(find_labeled_state_volumes)" || exit 1
      while IFS= read -r v; do
        [ -n "$v" ] && labeled+=("$v")
      done <<<"$labeled_out"
      if [ "${#labeled[@]}" -eq 0 ]; then
        volumes_to_delete=()
      elif [ "${#labeled[@]}" -eq 1 ]; then
        validate_candidate_volume "${labeled[0]}"
        volumes_to_delete+=("${labeled[0]}")
      else
        die "multiple herdr-core state volumes match machine '${NAME}': ${labeled[*]}; set HERDR_MACHINE_STATE_VOLUME explicitly"
      fi
    fi
  fi

  # --- Destructive phase (only after preflight passes) ----------------------
  stop_and_remove_container

  if [ "$fresh" = true ]; then
    if ! cleanup_machine_state_volumes "${volumes_to_delete[@]}"; then
      exit 1
    fi
    if [ "${#volumes_to_delete[@]}" -gt 0 ]; then
      printf 'Removed container %s and dedicated core-state volume(s): %s (shared volumes kept).\n' "$NAME" "${volumes_to_delete[*]}"
    else
      printf 'Removed container %s (no dedicated core-state volume found; shared volumes kept).\n' "$NAME"
    fi
  else
    printf 'Removed container %s (state volumes kept).\n' "$NAME"
  fi
}

status() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die_usage "--name requires a value"
        NAME=$2
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die_usage "unknown status option: $1"
        ;;
    esac
  done

  [ -n "$NAME" ] || die_usage "--name must not be empty"
  require_prereqs
  resolve_volumes
  if ! container_exists; then
    printf 'Container %s does not exist.\n' "$NAME"
    exit 1
  fi
  run_cmd docker ps -a --filter "name=^/${NAME}$" \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
  if container_running; then
    container_exec_args "use_detected"
    run_cmd docker exec "${EXEC_ARGS[@]}" "$NAME" /usr/local/bin/hc server status
  fi
}

logs() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die_usage "--name requires a value"
        NAME=$2
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die_usage "unknown logs option: $1"
        ;;
    esac
  done

  [ -n "$NAME" ] || die_usage "--name must not be empty"
  require_prereqs
  container_exists || die "container does not exist: ${NAME}"
  run_cmd docker logs -f "$NAME"
}

shell() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --name)
        [ "$#" -ge 2 ] || die_usage "--name requires a value"
        NAME=$2
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die_usage "unknown shell option: $1"
        ;;
    esac
  done

  [ -n "$NAME" ] || die_usage "--name must not be empty"
  require_prereqs
  container_running || die "container is not running: ${NAME}"
  container_exec_args "use_detected"
  run_cmd docker exec -it "${EXEC_ARGS[@]}" "$NAME" /bin/zsh -l
}

command="${1:-}"
if [ "$#" -gt 0 ]; then
  shift
fi

case "$command" in
  start)
    start "$@"
    ;;
  stop)
    stop "$@"
    ;;
  status)
    status "$@"
    ;;
  logs)
    logs "$@"
    ;;
  shell)
    shell "$@"
    ;;
  help|-h|--help|"")
    usage
    ;;
  *)
    die_usage "unknown command: ${command} (run with --help)"
    ;;
esac
