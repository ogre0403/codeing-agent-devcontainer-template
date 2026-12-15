#!/usr/bin/env bash
# init-workspace.sh — 初始化 herdr-core (hc 0.1.23) 標準具名背景 terminals
#
# 管理 6 個具名背景 terminals（皆附帶 managed_by=init-workspace、role、workspace_cwd labels）：
#   1. opencode    — opencode --auto
#   2. codex       — codex --dangerously-bypass-approvals-and-sandbox
#   3. file-viewer — herdr-file-viewer（直接讀取 $XDG_CONFIG_HOME/herdr-file-viewer/config.toml）
#   4. openspec    — herdr-openspec ui（可依目標 cwd 自動開啟第一個 active change 的 tasks 分頁）
#   5. git         — 依序嘗試 git-igitt / git-igtii / git-graph
#   6. shell       — 無 argv 啟動，套用 Core config.toml 的 shell 設定（/bin/zsh -l）
#
# 特性：
#   - 整組零變更預檢 + 兩階段重建（階段一清除、階段二建立）+ 分離式本機逾時對帳
#   - 單進程持鎖（FD 9，flock / python3 fcntl.flock 共用鎖檔，子程序關 FD 9）
#   - 跨平台單調時鐘絕對截止時間逾時包裝（不依賴 GNU timeout）
#   - 完全無副作用的 --dry-run（零呼叫 hc，優先於 agent 靜默模式）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PATH="${SCRIPT_DIR}/$(basename "${BASH_SOURCE[0]}")"
ORIG_ARGV=("$@")

HC_BIN="${HC_BIN_PATH:-hc}"
ORIG_HC_SESSION="${HC_SESSION:-default}"
TARGET_SESSION=""
MACHINE=""
CWD="$PWD"
RESET=false
FORCE=false
DRY_RUN=false
OPENSPEC_AUTO_OPEN="${OPENSPEC_AUTO_OPEN:-true}"
OPENSPEC_TASKS_TAB="${OPENSPEC_TASKS_TAB:-4}"
LOCK_TIMEOUT="${INIT_WORKSPACE_LOCK_TIMEOUT:-30}"

usage() {
  cat <<'EOF'
Usage: init-workspace.sh [options]

Options:
  --cwd PATH               目標工作目錄（預設: $PWD）
  --on MACHINE             在已加入的遠端 herdr-core 機器上初始化（見 `hc machine ls`）
  --session NAME           切換本機 herdr-core session（透過 HC_SESSION 環境變數）
  --reset                  重建同 cwd 受管 terminals（搭配 --force 可清除跨 cwd/非受管衝突）
  --force                  僅可搭配 --reset 使用；單獨使用回傳退出碼 2
  --dry-run                完全無副作用的條件式預覽（零呼叫 hc）
  --no-openspec-auto-open  停用 openspec 自動開啟第一個 active change 的 tasks 分頁
  --openspec-tasks-tab N   指定 openspec tasks 分頁數字鍵（預設: 4）
  -h, --help               顯示此說明

Examples:
  ./scripts/init-workspace.sh
  ./scripts/init-workspace.sh --cwd /workspaces/demo
  ./scripts/init-workspace.sh --reset
  ./scripts/init-workspace.sh --reset --force --cwd /workspaces/other
  ./scripts/init-workspace.sh --on box --cwd /workspaces/demo
  ./scripts/init-workspace.sh --session dev --dry-run
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --cwd)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "錯誤: --cwd 需要指定路徑" >&2
        usage >&2
        exit 2
      fi
      CWD="$2"
      shift 2
      ;;
    --on)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "錯誤: --on 需要指定機器名稱" >&2
        usage >&2
        exit 2
      fi
      MACHINE="$2"
      shift 2
      ;;
    --session)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "錯誤: --session 需要指定 session 名稱" >&2
        usage >&2
        exit 2
      fi
      TARGET_SESSION="$2"
      shift 2
      ;;
    --reset)
      RESET=true
      shift
      ;;
    --force)
      FORCE=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --no-openspec-auto-open)
      OPENSPEC_AUTO_OPEN=false
      shift
      ;;
    --openspec-tasks-tab)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "錯誤: --openspec-tasks-tab 需要指定分頁鍵" >&2
        usage >&2
        exit 2
      fi
      OPENSPEC_TASKS_TAB="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      echo "未知參數: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ "$#" -gt 0 ]; then
  echo "未知參數: $1" >&2
  usage >&2
  exit 2
fi

if [ "$FORCE" = true ] && [ "$RESET" != true ]; then
  echo "錯誤: --force 不可單獨使用，必須搭配 --reset" >&2
  usage >&2
  exit 2
fi

# Preserve original session before applying --session override.
if [ -n "$TARGET_SESSION" ]; then
  export HC_SESSION="$TARGET_SESSION"
fi
EFFECTIVE_SESSION="${HC_SESSION:-default}"

# Prerequisite check: python3 is always required (cross-platform timeout, JSON schema validation, locking).
if ! command -v python3 >/dev/null 2>&1; then
  echo "錯誤: 找不到 python3，無法執行跨平台逾時包裝、JSON schema 檢核與互斥鎖" >&2
  exit 1
fi

# Normalize target CWD (local: abspath + normpath; remote: posix normpath only).
CWD="$(python3 -c '
import os, posixpath, sys
cwd = sys.argv[1]
machine = sys.argv[2]
if machine:
    print(posixpath.normpath(cwd))
else:
    print(os.path.normpath(os.path.abspath(cwd)))
' "$CWD" "$MACHINE")"

# --- Zero-side-effect --dry-run (runs BEFORE agent log creation; ZERO file writes & ZERO hc calls) -
if [ "$DRY_RUN" = true ]; then
  _target_desc="local (session=${EFFECTIVE_SESSION})"
  _on_preview=""
  _addr_prefix=""
  if [ -n "$MACHINE" ]; then
    _target_desc="remote (machine=${MACHINE})"
    _on_preview=" --on ${MACHINE}"
    _addr_prefix="${MACHINE}/"
  fi

  {
    printf '[dry-run] 條件式預覽（零呼叫 hc、零寫檔，實際執行將先完成整組預檢與工具解析）\n'
    printf '[dry-run] 目標: %s | cwd: %s | reset=%s force=%s\n' "$_target_desc" "$CWD" "$RESET" "$FORCE"
    printf '[dry-run] 預檢工具與目錄: %s exec%s --cwd %q --timeout 5 -- python3 -c <probe>\n' "$HC_BIN" "$_on_preview" "$CWD"
    if [ "$RESET" = true ]; then
      if [ "$FORCE" = true ]; then
        printf '[dry-run] 階段一（條件式清除含跨 cwd/非受管衝突）: 對待清項目執行 %s kill %s<address> -> %s rm %s<address>\n' \
          "$HC_BIN" "$_addr_prefix" "$HC_BIN" "$_addr_prefix"
      else
        printf '[dry-run] 階段一（條件式清除同 cwd 受管項目）: 對待清項目執行 %s kill %s<address> -> %s rm %s<address>\n' \
          "$HC_BIN" "$_addr_prefix" "$HC_BIN" "$_addr_prefix"
      fi
    else
      printf '[dry-run] 階段一（條件式清理同 cwd 受管 finished 記錄）: %s rm %s<address>\n' "$HC_BIN" "$_addr_prefix"
    fi
    printf '[dry-run] 階段二（條件式建立 6 個具名背景 terminals）:\n'
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name opencode%s --cwd %q --label managed_by=init-workspace --label role=opencode --label workspace_cwd=%q -- <resolved-opencode> --auto\n' \
      "$HC_BIN" "$_on_preview" "$CWD" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name codex%s --cwd %q --label managed_by=init-workspace --label role=codex --label workspace_cwd=%q -- <resolved-codex> --dangerously-bypass-approvals-and-sandbox\n' \
      "$HC_BIN" "$_on_preview" "$CWD" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name file-viewer%s --cwd %q --label managed_by=init-workspace --label role=file-viewer --label workspace_cwd=%q -- <resolved-herdr-file-viewer>\n' \
      "$HC_BIN" "$_on_preview" "$CWD" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name openspec%s --cwd %q --label managed_by=init-workspace --label role=openspec --label workspace_cwd=%q -- <resolved-herdr-openspec> ui\n' \
      "$HC_BIN" "$_on_preview" "$CWD" "$CWD"
    if [ "$OPENSPEC_AUTO_OPEN" = "true" ]; then
      printf '[dry-run]   (條件式 openspec 導覽) %s exec%s --cwd %q --timeout 5 -- <resolved-openspec> list --json\n' \
        "$HC_BIN" "$_on_preview" "$CWD"
      printf '[dry-run]   (若 active_count > 0，10s 絕對截止) %s read %s<openspec-id> --lines 30 && %s keys %s<openspec-id> j / enter / %s\n' \
        "$HC_BIN" "$_addr_prefix" "$HC_BIN" "$_addr_prefix" "$OPENSPEC_TASKS_TAB"
    else
      printf '[dry-run]   (openspec 自動導覽已停用: --no-openspec-auto-open)\n'
    fi
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name git%s --cwd %q --label managed_by=init-workspace --label role=git --label workspace_cwd=%q -- <resolved-git-igitt|git-igtii|git-graph>\n' \
      "$HC_BIN" "$_on_preview" "$CWD" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name shell%s --cwd %q --label managed_by=init-workspace --label role=shell --label workspace_cwd=%q\n' \
      "$HC_BIN" "$_on_preview" "$CWD" "$CWD"
  } >&2
  exit 0
fi

# --- Agent silent mode (non-dry-run only) ----------------------------------
is_agent_env() {
  if [ "${AGENT:-}" = "1" ] || [ -n "${AI_AGENT:-}" ]; then
    return 0
  fi
  if ps -o comm= -p "$PPID" 2>/dev/null | grep -qE 'opencode|codex|claude'; then
    return 0
  fi
  return 1
}

if [ -z "${_INIT_WORKSPACE_AGENT_LOG_SET:-}" ] && is_agent_env; then
  # Atomically create an exclusive 0600 log file (O_CREAT|O_EXCL|O_NOFOLLOW via mkstemp)
  # inside sticky /tmp so concurrent runs never truncate or follow symlinks.
  _AGENT_LOG="$(python3 -c '
import os, tempfile, time
fd, path = tempfile.mkstemp(
    prefix=f"init-workspace-agent-{int(time.time()*1000)}-{os.getpid()}-",
    suffix=".log",
    dir="/tmp",
)
os.close(fd)
print(path)
')"
  export _INIT_WORKSPACE_AGENT_LOG_SET=1
  export _INIT_WORKSPACE_AGENT_LOG="$_AGENT_LOG"
  exec >>"$_AGENT_LOG" 2>&1
fi

# --- Non-dry-run prerequisite check for hc ---------------------------------
if ! command -v "$HC_BIN" >/dev/null 2>&1; then
  echo "錯誤: 找不到 hc 二進位檔 (HC_BIN=${HC_BIN})；請確認 herdr-core (hc) 已安裝於 PATH 或設定 HC_BIN_PATH" >&2
  exit 1
fi

# --- Resolve lock directory path (safely opened with O_NOFOLLOW inside exec python3) -
if [ -n "${INIT_WORKSPACE_LOCK_DIR:-}" ]; then
  _IW_LOCK_DIR="$INIT_WORKSPACE_LOCK_DIR"
elif [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "${XDG_RUNTIME_DIR}" ] && [ -w "${XDG_RUNTIME_DIR}" ]; then
  _IW_LOCK_DIR="${XDG_RUNTIME_DIR}/init-workspace-locks"
else
  _IW_LOCK_DIR="/tmp/init-workspace-locks-$(id -u)"
fi

if [ -n "$MACHINE" ]; then
  _IW_LOCK_KEY="remote:${MACHINE}"
else
  _IW_LOCK_KEY="local:${EFFECTIVE_SESSION}"
fi

# --- Replace bash with single python3 process holding FD 9 (O_CLOEXEC) -----
# This guarantees the exact single process executing the critical section holds
# the kernel flock(2) lock (interoperable with OS flock(1)), and all spawned
# external commands (hc, etc.) close FD 9 via O_CLOEXEC + close_fds=True.
export _IW_HC_BIN="$HC_BIN"
export _IW_MACHINE="$MACHINE"
export _IW_CWD="$CWD"
export _IW_RESET="$RESET"
export _IW_FORCE="$FORCE"
export _IW_ORIG_HC_SESSION="$ORIG_HC_SESSION"
export _IW_EFFECTIVE_SESSION="$EFFECTIVE_SESSION"
export _IW_OPENSPEC_AUTO_OPEN="$OPENSPEC_AUTO_OPEN"
export _IW_OPENSPEC_TASKS_TAB="$OPENSPEC_TASKS_TAB"
export _IW_LOCK_DIR
export _IW_LOCK_KEY
export _IW_LOCK_TIMEOUT="$LOCK_TIMEOUT"

exec python3 - <<'PY'
import fcntl
import json
import os
import posixpath
import re
import signal
import stat
import subprocess
import sys
import time

HC_BIN = os.environ["_IW_HC_BIN"]
MACHINE = os.environ["_IW_MACHINE"]
TARGET_CWD = os.environ["_IW_CWD"]
RESET = os.environ["_IW_RESET"] == "true"
FORCE = os.environ["_IW_FORCE"] == "true"
ORIG_HC_SESSION = os.environ["_IW_ORIG_HC_SESSION"]
EFFECTIVE_SESSION = os.environ["_IW_EFFECTIVE_SESSION"]
OPENSPEC_AUTO_OPEN = os.environ["_IW_OPENSPEC_AUTO_OPEN"] == "true"
OPENSPEC_TASKS_TAB = os.environ["_IW_OPENSPEC_TASKS_TAB"]
LOCK_DIR = os.environ["_IW_LOCK_DIR"]
LOCK_KEY = os.environ["_IW_LOCK_KEY"]
LOCK_TIMEOUT = float(os.environ["_IW_LOCK_TIMEOUT"])
CALLER_TERMINAL_ID = os.environ.get("HC_TERMINAL_ID", "")
OPENSPEC_NAV_BUDGET = float(os.environ.get("INIT_WORKSPACE_OPENSPEC_NAV_TIMEOUT", "10.0"))

MANAGED_SPECS = [
    {"name": "opencode",    "role": "opencode",    "tools": ["opencode"],                          "args": ["--auto"]},
    {"name": "codex",       "role": "codex",       "tools": ["codex"],                             "args": ["--dangerously-bypass-approvals-and-sandbox"]},
    {"name": "file-viewer", "role": "file-viewer", "tools": ["herdr-file-viewer"],                 "args": []},
    {"name": "openspec",    "role": "openspec",    "tools": ["herdr-openspec"],                    "args": ["ui"]},
    {"name": "git",         "role": "git",         "tools": ["git-igitt", "git-igtii", "git-graph"], "args": []},
    {"name": "shell",       "role": "shell",       "tools": [],                                    "args": []},
]
MANAGED_NAMES = {s["name"] for s in MANAGED_SPECS}
PROBE_CANDIDATES = [
    "opencode",
    "codex",
    "herdr-file-viewer",
    "herdr-openspec",
    "openspec",
    "git-igitt",
    "git-igtii",
    "git-graph",
]
VALID_TERMINAL_STATES = {"live", "finished"}
VALID_MACHINE_STATES = {"connecting", "connected", "needs_login", "unreachable"}

TARGET_TAG = f"machine={MACHINE}" if MACHINE else f"session={EFFECTIVE_SESSION}"
ON_ARGS = ["--on", MACHINE] if MACHINE else []


def log(msg: str) -> None:
    sys.stderr.write(f"[init-workspace | {TARGET_TAG} | cwd={TARGET_CWD}] {msg}\n")
    sys.stderr.flush()


def norm_cwd(path: str) -> str:
    if not path:
        return ""
    return posixpath.normpath(path)


def run_with_timeout(cmd, call_timeout: float, hard_deadline=None, capture_output: bool = True):
    """Cross-platform monotonic-clock timeout wrapper (no GNU timeout).

    - Computes effective_end = min(hard_deadline, now + call_timeout).
    - Re-checks time.monotonic() immediately before Popen; if now >= effective_end,
      returns (124, "", "") WITHOUT spawning the child process.
    - Runs child in its own process group (start_new_session=True, close_fds=True).
    - Includes SIGTERM -> SIGKILL grace entirely inside effective_end.
    - Whenever SIGTERM is sent (timed_out=True), ALWAYS returns exit code 124 even if
      the child exits 0 during the grace window.
    """
    now = time.monotonic()
    effective_end = now + float(call_timeout)
    if hard_deadline is not None and float(hard_deadline) < effective_end:
        effective_end = float(hard_deadline)

    now = time.monotonic()
    if now >= effective_end:
        return 124, "", ""

    remaining = effective_end - now
    grace = min(0.5, remaining * 0.25)
    term_at = max(now, effective_end - grace)

    stdout_pipe = subprocess.PIPE if capture_output else None
    stderr_pipe = subprocess.PIPE if capture_output else None
    proc = subprocess.Popen(
        cmd,
        stdout=stdout_pipe,
        stderr=stderr_pipe,
        text=True,
        start_new_session=True,
        close_fds=True,
    )

    timed_out = False
    out = ""
    err = ""
    try:
        wait_term = max(0.0, term_at - time.monotonic())
        if capture_output:
            out, err = proc.communicate(timeout=wait_term)
        else:
            proc.wait(timeout=wait_term)
        return proc.returncode, out or "", err or ""
    except subprocess.TimeoutExpired:
        timed_out = True
        try:
            os.killpg(proc.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        kill_wait = max(0.0, effective_end - time.monotonic())
        try:
            if capture_output:
                out, err = proc.communicate(timeout=kill_wait)
            else:
                proc.wait(timeout=kill_wait)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            if capture_output:
                try:
                    out, err = proc.communicate()
                except Exception:
                    proc.wait()
            else:
                proc.wait()
        # Wrapper sent SIGTERM => MUST return 124 regardless of child's grace exit code.
        if timed_out:
            return 124, out or "", err or ""
        return proc.returncode, out or "", err or ""


def _is_strict_int(v) -> bool:
    return isinstance(v, int) and not isinstance(v, bool)


def _validate_labels(labels) -> bool:
    if not isinstance(labels, dict):
        return False
    return all(isinstance(k, str) and isinstance(v, str) for k, v in labels.items())


def validate_status_schema(data) -> str | None:
    if not isinstance(data, dict):
        return "status payload is not a JSON object"
    if "error" in data:
        return f"status payload contains error: {data['error']!r}"
    pid = data.get("pid")
    ver = data.get("version")
    if not _is_strict_int(pid) or pid <= 0:
        return f"invalid pid in status: {pid!r}"
    if not isinstance(ver, str) or not ver.strip():
        return f"invalid version in status: {ver!r}"
    return None


def validate_ls_schema(data, require_machine: str = "") -> str | None:
    if not isinstance(data, dict):
        return "ls payload is not a JSON object"
    if "error" in data:
        return f"ls payload contains error: {data['error']!r}"
    if "terminals" not in data or not isinstance(data["terminals"], list):
        return "missing or non-list 'terminals' in ls payload"
    if "hidden_finished" not in data or not _is_strict_int(data["hidden_finished"]) or data["hidden_finished"] < 0:
        return f"missing or invalid 'hidden_finished' in ls payload: {data.get('hidden_finished')!r}"

    if "machines" in data:
        if not isinstance(data["machines"], list):
            return "'machines' in ls payload is not a list"
        for idx, m in enumerate(data["machines"]):
            if not isinstance(m, dict):
                return f"machines[{idx}] is not an object"
            mname = m.get("name")
            mstate = m.get("state")
            if not isinstance(mname, str) or not mname:
                return f"machines[{idx}] invalid name: {mname!r}"
            if not isinstance(mstate, str) or mstate not in VALID_MACHINE_STATES:
                return f"machines[{idx}] invalid state: {mstate!r}"
        machines_list = data["machines"]
    else:
        machines_list = []

    if require_machine:
        matched = [m for m in machines_list if m["name"] == require_machine]
        if not matched:
            return f"remote machine '{require_machine}' not found in hc ls machines list"
        if matched[0]["state"] != "connected":
            return f"remote machine '{require_machine}' is not connected (state={matched[0]['state']})"

    for idx, t in enumerate(data["terminals"]):
        if not isinstance(t, dict):
            return f"terminals[{idx}] is not an object"
        addr = t.get("address")
        if not isinstance(addr, str) or not addr:
            return f"terminals[{idx}] missing or invalid address: {addr!r}"
        cwd = t.get("cwd")
        if not isinstance(cwd, str):
            return f"terminals[{idx}] missing or non-string cwd: {cwd!r}"
        state = t.get("state")
        if not isinstance(state, str) or state not in VALID_TERMINAL_STATES:
            return f"terminals[{idx}] missing or invalid state: {state!r}"
        if "name" in t and t["name"] is not None and not isinstance(t["name"], str):
            return f"terminals[{idx}] invalid name type: {t['name']!r}"
        if "labels" in t:
            if not _validate_labels(t["labels"]):
                return f"terminals[{idx}] invalid labels: {t['labels']!r}"
            if "name" not in t:
                return f"terminals[{idx}] full terminal object missing required 'name' key"

    return None


def validate_get_schema(data, expected_address: str) -> str | None:
    if not isinstance(data, dict):
        return "get payload is not a JSON object"
    if "error" in data:
        return f"get payload contains error: {data['error']!r}"
    addr = data.get("address")
    if not isinstance(addr, str) or addr != expected_address:
        return f"get payload address mismatch: expected={expected_address!r}, got={addr!r}"
    if "name" not in data or (data["name"] is not None and not isinstance(data["name"], str)):
        return f"get payload missing required 'name' key or invalid type: {data.get('name')!r}"
    cwd = data.get("cwd")
    if not isinstance(cwd, str):
        return f"get payload missing or non-string cwd: {cwd!r}"
    state = data.get("state")
    if not isinstance(state, str) or state not in VALID_TERMINAL_STATES:
        return f"get payload invalid state: {state!r}"
    if "labels" not in data or not _validate_labels(data["labels"]):
        return f"get payload missing or invalid labels: {data.get('labels')!r}"
    return None


def hc_json(kind: str, hc_args, call_timeout: float = 3.0, hard_deadline=None, expected_address: str = ""):
    """Run an hc JSON query with strict exit-code + schema/type validation and 1 retry."""
    last_reason = "unknown error"
    for attempt in (1, 2):
        rc, out, err = run_with_timeout([HC_BIN] + hc_args, call_timeout=call_timeout, hard_deadline=hard_deadline)
        if rc != 0:
            last_reason = f"exit={rc}" + (f" stderr={err.strip()}" if err.strip() else "")
            log(f"警告: hc {' '.join(hc_args)} 失敗 ({last_reason})，嘗試 {attempt}/2")
            if hard_deadline is not None and time.monotonic() >= hard_deadline:
                break
            continue
        if not out.strip():
            last_reason = "empty stdout"
            log(f"警告: hc {' '.join(hc_args)} 無輸出，嘗試 {attempt}/2")
            continue
        try:
            parsed = json.loads(out)
        except Exception as exc:
            last_reason = f"invalid JSON: {exc}"
            log(f"警告: hc {' '.join(hc_args)} 回傳非合法 JSON ({exc})，嘗試 {attempt}/2")
            continue

        if kind == "status":
            schema_err = validate_status_schema(parsed)
        elif kind == "ls":
            schema_err = validate_ls_schema(parsed, require_machine=MACHINE)
        elif kind == "get":
            schema_err = validate_get_schema(parsed, expected_address=expected_address)
        else:
            raise ValueError(f"unknown kind: {kind}")

        if schema_err is not None:
            last_reason = f"schema error: {schema_err}"
            log(f"警告: hc {' '.join(hc_args)} 未通過 schema 檢核 ({schema_err})，嘗試 {attempt}/2")
            continue
        return parsed, None

    return None, last_reason


def in_target_scope(address: str) -> bool:
    if MACHINE:
        return address.startswith(f"{MACHINE}/")
    return "/" not in address


def query_target_snapshot(call_timeout: float = 3.0, enrich_managed: bool = True, hard_deadline=None):
    """Query full `hc ls --all --json`, verify schema + target machine + hidden_finished,
    and enrich managed-name records via `hc get <address> --json` when `labels` is absent.
    Returns (snapshot_dict, error_string_or_None).
    """
    data, err = hc_json("ls", ["ls", "--all", "--json"], call_timeout=call_timeout, hard_deadline=hard_deadline)
    if err is not None:
        return None, err

    target_terms = []
    for t in data["terminals"]:
        if not in_target_scope(t["address"]):
            continue
        t_copy = dict(t)
        if "name" not in t_copy:
            t_copy["name"] = None
        if enrich_managed and t_copy["name"] in MANAGED_NAMES and "labels" not in t_copy:
            full_t, get_err = hc_json(
                "get",
                ["get", t_copy["address"], "--json"],
                call_timeout=call_timeout,
                hard_deadline=hard_deadline,
                expected_address=t_copy["address"],
            )
            if get_err is not None:
                return None, f"hc get {t_copy['address']} failed: {get_err}"
            t_copy["name"] = full_t["name"]
            t_copy["cwd"] = full_t["cwd"]
            t_copy["state"] = full_t["state"]
            t_copy["labels"] = full_t["labels"]
        elif "labels" not in t_copy:
            t_copy["labels"] = {}
        target_terms.append(t_copy)

    return {
        "hidden_finished": data["hidden_finished"],
        "machines": data.get("machines", []),
        "terminals": target_terms,
    }, None


def probe_core_tools():
    """Probe target CWD and normalize candidate tools to verified executable absolute paths
    inside the target Core's actual PATH and CWD (no `sh -lc`)."""
    probe_code = (
        "import json, os, shutil; "
        f"cands = {PROBE_CANDIDATES!r}; "
        "cwd = os.getcwd(); "
        "tools = {}; "
        "\nfor n in cands:\n"
        "    p = shutil.which(n)\n"
        "    if p:\n"
        "        ap = os.path.abspath(p)\n"
        "        tools[n] = ap if (os.path.isfile(ap) and os.access(ap, os.X_OK)) else None\n"
        "    else:\n"
        "        tools[n] = None\n"
        "print(json.dumps({'cwd_ok': os.path.isdir(cwd), 'cwd': cwd, 'tools': tools}))\n"
    )
    cmd = [HC_BIN, "exec"] + ON_ARGS + ["--cwd", TARGET_CWD, "--timeout", "5", "--", "python3", "-c", probe_code]
    rc, out, err = run_with_timeout(cmd, call_timeout=7.0)
    if rc != 0:
        return None, f"hc exec 工具探測失敗 (exit={rc}" + (f", stderr={err.strip()}" if err.strip() else "") + ")"
    if not out.strip():
        return None, "hc exec 工具探測無輸出"
    try:
        data = json.loads(out)
    except Exception as exc:
        return None, f"hc exec 工具探測回傳非合法 JSON: {exc}"
    if not isinstance(data, dict) or not isinstance(data.get("cwd_ok"), bool) or not isinstance(data.get("tools"), dict):
        return None, f"hc exec 工具探測 JSON 結構無效: {data!r}"
    tools = data["tools"]
    for name in PROBE_CANDIDATES:
        if name not in tools:
            return None, f"hc exec 工具探測缺少必要工具鍵: {name}"
        val = tools[name]
        if val is not None:
            if not isinstance(val, str) or not val.startswith("/"):
                return None, f"hc exec 工具探測路徑無效 ({name}={val!r})"
    return data, None


def is_protected_caller(term: dict) -> bool:
    if MACHINE:
        return False
    if EFFECTIVE_SESSION != ORIG_HC_SESSION:
        return False
    if not CALLER_TERMINAL_ID:
        return False
    return term["address"] == CALLER_TERMINAL_ID


def is_managed_same_cwd(term: dict) -> bool:
    labels = term.get("labels") or {}
    if labels.get("managed_by") != "init-workspace":
        return False
    if norm_cwd(term["cwd"]) != norm_cwd(TARGET_CWD):
        return False
    ws_cwd = labels.get("workspace_cwd")
    if ws_cwd and norm_cwd(ws_cwd) != norm_cwd(TARGET_CWD):
        return False
    return True


def resolve_spec_bin(spec: dict, probed_tools: dict):
    if spec["name"] == "shell":
        return None, True  # shell has no argv and is always available
    for tool in spec["tools"]:
        path = probed_tools.get(tool)
        if path:
            return path, True
    return None, False


def clear_terminal_item(item: dict) -> bool:
    """Clear a single scheduled terminal (live or finished) with separate timeout reconciliation."""
    addr = item["address"]
    name = item["name"]
    state = item["state"]
    need_rm = (state == "finished")

    if state == "live":
        log(f"清除 live terminal: {name} ({addr})")
        rc, _out, err = run_with_timeout([HC_BIN, "kill", addr], call_timeout=5.0)
        if rc == 124:
            log(f"警告: hc kill {addr} 本機逾時 (124)，重查完整清單進行對帳...")
            snap, snap_err = query_target_snapshot(call_timeout=5.0, enrich_managed=False)
            if snap_err is not None or snap["hidden_finished"] != 0:
                log(f"錯誤: hc kill {addr} 逾時後無法對帳 ({snap_err or 'hidden_finished != 0'})")
                return False
            matched = [t for t in snap["terminals"] if t["address"] == addr]
            if not matched:
                # Branch A: already disappeared -> skip rm!
                log(f"對帳確認: {addr} 已自完整清單消失，跳過 hc rm")
                return True
            if matched[0]["state"] == "finished":
                # Branch B: transitioned to finished -> proceed to rm!
                log(f"對帳確認: {addr} 已轉為 finished，續行 hc rm")
                need_rm = True
            else:
                # Branch C: still live -> failed
                log(f"錯誤: 對帳結果 {addr} 仍為 live，kill 失敗")
                return False
        elif rc != 0:
            log(f"錯誤: hc kill {addr} 失敗 (exit={rc}" + (f", {err.strip()}" if err.strip() else "") + ")")
            return False
        else:
            # Poll with monotonic clock up to 5.0s for transition to finished or disappearance.
            poll_deadline = time.monotonic() + 5.0
            transitioned = False
            while True:
                snap, snap_err = query_target_snapshot(call_timeout=3.0, enrich_managed=False, hard_deadline=poll_deadline)
                if snap_err is None and snap["hidden_finished"] == 0:
                    matched = [t for t in snap["terminals"] if t["address"] == addr]
                    if not matched:
                        # Already disappeared -> skip rm!
                        return True
                    if matched[0]["state"] == "finished":
                        need_rm = True
                        transitioned = True
                        break
                if time.monotonic() >= poll_deadline:
                    break
                time.sleep(min(0.2, max(0.0, poll_deadline - time.monotonic())))
            if not transitioned:
                log(f"錯誤: 等待 {addr} 轉為 finished 逾時 (5s)")
                return False

    if need_rm:
        log(f"移除 finished terminal: {name} ({addr})")
        rc, _out, err = run_with_timeout([HC_BIN, "rm", addr], call_timeout=5.0)
        if rc == 124:
            log(f"警告: hc rm {addr} 本機逾時 (124)，重查完整清單進行對帳...")
            snap, snap_err = query_target_snapshot(call_timeout=5.0, enrich_managed=False)
            if snap_err is not None or snap["hidden_finished"] != 0:
                log(f"錯誤: hc rm {addr} 逾時後無法對帳 ({snap_err or 'hidden_finished != 0'})")
                return False
            if any(t["address"] == addr for t in snap["terminals"]):
                log(f"錯誤: 對帳結果 {addr} 仍存在於清單中，rm 失敗")
                return False
            log(f"對帳確認: {addr} 已自完整清單完全消失")
            return True
        if rc != 0:
            log(f"錯誤: hc rm {addr} 失敗 (exit={rc}" + (f", {err.strip()}" if err.strip() else "") + ")")
            return False
    return True


def auto_open_openspec_tasks(openspec_addr: str, resolved_openspec_cli: str | None) -> bool:
    """Auto-navigate openspec TUI to first active change's tasks tab within a single
    absolute monotonic deadline. Returns True on success/clean skip, False on partial failure."""
    if not OPENSPEC_AUTO_OPEN:
        log("openspec 自動導覽已停用 (--no-openspec-auto-open)")
        return True

    if not resolved_openspec_cli:
        log("警告: 目標 Core 找不到 openspec CLI，停於 list view")
        return True

    # Query active changes in target CWD via target Core (local 7s / remote 5s).
    list_cmd = [HC_BIN, "exec"] + ON_ARGS + ["--cwd", TARGET_CWD, "--timeout", "5", "--", resolved_openspec_cli, "list", "--json"]
    rc, out, err = run_with_timeout(list_cmd, call_timeout=7.0)
    if rc != 0:
        log(f"警告: 查詢目標 cwd 之 openspec list --json 失敗或逾時 (exit={rc}" + (f", {err.strip()}" if err.strip() else "") + ")")
        return False
    try:
        list_data = json.loads(out)
        changes = list_data.get("changes")
        if not isinstance(changes, list):
            raise ValueError("missing changes array")
        active_count = len(changes)
    except Exception as exc:
        log(f"警告: 解析 openspec list --json 失敗 ({exc})")
        return False

    if active_count <= 0:
        log("openspec: 目標 cwd 無 active change (active=0)，停於 list view")
        return True

    log(f"openspec: 目標 cwd 有 {active_count} 個 active change，於 {OPENSPEC_NAV_BUDGET:g}s 絕對期限內導覽至 tasks (tab {OPENSPEC_TASKS_TAB})")
    hard_deadline = time.monotonic() + OPENSPEC_NAV_BUDGET
    ready_pat = re.compile(r"No active changes|archived|active|proposal|specs|changes|OpenSpec", re.IGNORECASE)

    ready = False
    consecutive_read_failures = 0
    while True:
        if time.monotonic() >= hard_deadline:
            break
        rc, out, err = run_with_timeout(
            [HC_BIN, "read", openspec_addr, "--lines", "30"],
            call_timeout=3.0,
            hard_deadline=hard_deadline,
        )
        if rc == 124:
            if time.monotonic() >= hard_deadline:
                break
            consecutive_read_failures += 1
            if consecutive_read_failures >= 2:
                log(f"警告: hc read {openspec_addr} 連續逾時，提前結束 openspec 導覽")
                return False
            continue
        if rc != 0:
            consecutive_read_failures += 1
            # Check if terminal exited early
            if time.monotonic() < hard_deadline:
                t_info, t_err = hc_json(
                    "get",
                    ["get", openspec_addr, "--json"],
                    call_timeout=2.0,
                    hard_deadline=hard_deadline,
                    expected_address=openspec_addr,
                )
                if t_err is None and t_info["state"] == "finished":
                    log(f"警告: openspec terminal ({openspec_addr}) 已提前結束，停止導覽")
                    return False
            if consecutive_read_failures >= 2:
                log(f"警告: hc read {openspec_addr} 連續失敗 (exit={rc})，停止 openspec 導覽")
                return False
            continue

        consecutive_read_failures = 0
        if ready_pat.search(out):
            ready = True
            break

        # Stop early if terminal already exited while showing non-matching output.
        if time.monotonic() < hard_deadline:
            t_info, t_err = hc_json(
                "get",
                ["get", openspec_addr, "--json"],
                call_timeout=2.0,
                hard_deadline=hard_deadline,
                expected_address=openspec_addr,
            )
            if t_err is None and t_info["state"] == "finished":
                log(f"警告: openspec terminal ({openspec_addr}) 已提前結束，停止導覽")
                return False
            rem = hard_deadline - time.monotonic()
            if rem <= 0:
                break
            time.sleep(min(0.25, rem))

    if not ready:
        log(f"警告: openspec ({openspec_addr}) 未於 {OPENSPEC_NAV_BUDGET:g}s 期限內就緒，跳過自動導覽")
        return False

    # Send navigation keys (j -> enter -> OPENSPEC_TASKS_TAB) under the SAME hard_deadline.
    key_steps = [
        ("j", 0.2),
        ("enter", 0.4),
        (OPENSPEC_TASKS_TAB, 0.0),
    ]
    for key, pause_after in key_steps:
        rc, _out, err = run_with_timeout(
            [HC_BIN, "keys", openspec_addr, key],
            call_timeout=3.0,
            hard_deadline=hard_deadline,
        )
        if rc != 0:
            log(f"警告: hc keys {openspec_addr} {key} 失敗或逾時 (exit={rc}" + (f", {err.strip()}" if err.strip() else "") + ")")
            return False
        if pause_after > 0:
            rem = hard_deadline - time.monotonic()
            if rem <= 0:
                log("警告: openspec 導覽已達絕對截止時間")
                return False
            time.sleep(min(pause_after, rem))

    log(f"openspec: 已完成自動導覽 ({openspec_addr} -> tab {OPENSPEC_TASKS_TAB})")
    return True


def acquire_lock_in_process() -> int:
    """Safely open per-UID 0700 lock directory (O_NOFOLLOW + fstat UID check BEFORE fchmod)
    and acquire kernel flock(2) on FD 9 with O_CLOEXEC inside THIS orchestrator process."""
    my_uid = os.getuid()
    try:
        os.mkdir(LOCK_DIR, 0o700)
    except FileExistsError:
        pass
    except OSError as exc:
        log(f"錯誤: 無法建立鎖目錄 {LOCK_DIR}: {exc}")
        sys.exit(1)

    dir_flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_DIRECTORY", 0)
    try:
        dir_fd = os.open(LOCK_DIR, dir_flags)
    except OSError as exc:
        log(f"錯誤: 拒絕開啟鎖目錄 {LOCK_DIR}（可能為符號連結或無權限）: {exc}")
        sys.exit(1)

    fname = f"{LOCK_KEY.encode('utf-8').hex()}.lock"
    lpath = f"{LOCK_DIR}/{fname}"
    try:
        dst = os.fstat(dir_fd)
        if not stat.S_ISDIR(dst.st_mode):
            log(f"錯誤: 鎖路徑非目錄: {LOCK_DIR}")
            sys.exit(1)
        if dst.st_uid != my_uid:
            log(f"錯誤: 鎖目錄 {LOCK_DIR} 擁有者為 UID {dst.st_uid}（預期 {my_uid}）")
            sys.exit(1)
        os.fchmod(dir_fd, 0o700)

        file_flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
        try:
            fd = os.open(fname, file_flags, 0o600, dir_fd=dir_fd)
        except OSError as exc:
            log(f"錯誤: 拒絕開啟鎖檔 {lpath}: {exc}")
            sys.exit(1)
    finally:
        os.close(dir_fd)

    fst = os.fstat(fd)
    if not stat.S_ISREG(fst.st_mode) or fst.st_uid != my_uid:
        os.close(fd)
        log(f"錯誤: 鎖檔 {lpath} 非目前 UID ({my_uid}) 擁有之一般檔案")
        sys.exit(1)

    deadline = time.monotonic() + LOCK_TIMEOUT
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.monotonic() >= deadline:
                os.close(fd)
                log(f"錯誤: 無法於 {LOCK_TIMEOUT:g}s 內取得互斥鎖: {lpath}")
                sys.exit(1)
            time.sleep(0.05)

    if fd != 9:
        os.dup2(fd, 9)
        os.close(fd)
    os.set_inheritable(9, False)
    return 9


def main() -> int:
    # 0. Acquire single-process kernel flock(2) on FD 9 (O_CLOEXEC).
    acquire_lock_in_process()

    # 1. Verify local client core is reachable with strict status schema.
    _status, st_err = hc_json("status", ["server", "status", "--json"], call_timeout=3.0)
    if st_err is not None:
        log(f"錯誤: herdr-core 無法存取或回應異常 ({st_err})；請檢查 `hc server status`")
        return 1

    # 2. Query full snapshot & validate schema + remote machine connection.
    snap, ls_err = query_target_snapshot(call_timeout=3.0, enrich_managed=True)
    if ls_err is not None:
        log(f"錯誤: 取得目標 terminal 清單失敗 ({ls_err})；請檢查 `hc server status`")
        return 1

    if snap["hidden_finished"] != 0:
        log(f"錯誤: hc ls --all 回報 hidden_finished={snap['hidden_finished']} > 0，無法保證完整衝突檢核，中止於變更前")
        return 1

    # 3. Structured tool & cwd probe via target Core (before ANY mutation).
    probe, probe_err = probe_core_tools()
    if probe_err is not None:
        log(f"錯誤: {probe_err}；中止於任何變更前")
        return 1
    if not probe["cwd_ok"]:
        log(f"錯誤: 目標工作目錄不存在或無法存取: {TARGET_CWD}")
        return 1
    probed_tools = probe["tools"]

    resolved_bins = {}
    tool_available = {}
    for spec in MANAGED_SPECS:
        b, ok = resolve_spec_bin(spec, probed_tools)
        resolved_bins[spec["name"]] = b
        tool_available[spec["name"]] = ok

    # 4. Whole-set Preflight (ZERO mutations).
    unauthorized_conflicts = []
    irreplaceable_conflicts = []
    clear_queue = []
    kept_live_names = set()

    terms_by_name = {name: [] for name in MANAGED_NAMES}
    for t in snap["terminals"]:
        tname = t.get("name")
        if tname in terms_by_name:
            terms_by_name[tname].append(t)

    for spec in MANAGED_SPECS:
        name = spec["name"]
        records = terms_by_name[name]
        for t in records:
            same_managed = is_managed_same_cwd(t)
            protected = is_protected_caller(t)

            if same_managed:
                if t["state"] == "live":
                    if RESET:
                        if protected:
                            log(f"警告: 略過受保護之呼叫者 terminal: {name} ({t['address']})")
                            kept_live_names.add(name)
                        elif tool_available[name]:
                            clear_queue.append({
                                "address": t["address"],
                                "name": name,
                                "state": "live",
                                "is_cross_cwd": False,
                            })
                        else:
                            log(f"警告: {name} 工具缺失，--reset 保留既有同 cwd live terminal ({t['address']})")
                            kept_live_names.add(name)
                    else:
                        kept_live_names.add(name)
                else:
                    # same-cwd managed finished record -> schedule rm
                    clear_queue.append({
                        "address": t["address"],
                        "name": name,
                        "state": "finished",
                        "is_cross_cwd": False,
                    })
            else:
                # Cross-cwd OR unmanaged (live OR finished) conflict!
                labels = t.get("labels") or {}
                reason = (
                    f"非受管 (managed_by={labels.get('managed_by')!r})"
                    if labels.get("managed_by") != "init-workspace"
                    else f"跨 cwd (目前={t['cwd']}, 目標={TARGET_CWD})"
                )
                desc = f"{name} ({t['address']}, state={t['state']}, {reason})"
                if not (RESET and FORCE):
                    unauthorized_conflicts.append(desc)
                else:
                    if protected:
                        irreplaceable_conflicts.append(f"{desc} — 為受保護之呼叫者 terminal，無法替換")
                    elif not tool_available[name]:
                        irreplaceable_conflicts.append(f"{desc} — 目標 Core 缺少 {name} 所需工具，無法替換")
                    else:
                        clear_queue.append({
                            "address": t["address"],
                            "name": name,
                            "state": t["state"],
                            "is_cross_cwd": True,
                        })

    if unauthorized_conflicts:
        log("錯誤: 預檢偵測到未授權同名衝突（未執行任何變更；如確認要覆蓋請使用 --reset --force）:")
        for c in unauthorized_conflicts:
            log(f"  - {c}")
        return 1

    if irreplaceable_conflicts:
        log("錯誤: 預檢偵測到無法替換之跨 cwd / 非受管衝突（未執行任何變更，避免產生混合 cwd 工作區）:")
        for c in irreplaceable_conflicts:
            log(f"  - {c}")
        return 1

    # 5. Stage 1 — Clear Phase.
    has_error = False
    blocked_names = set()
    # Clear cross-cwd items first so any failure aborts immediately before Stage 2.
    ordered_clear = [i for i in clear_queue if i["is_cross_cwd"]] + [i for i in clear_queue if not i["is_cross_cwd"]]
    for item in ordered_clear:
        ok = clear_terminal_item(item)
        if not ok:
            if item["is_cross_cwd"]:
                log(f"錯誤: 跨 cwd / 非受管項目 {item['name']} ({item['address']}) 清除失敗，中止並不進入建立階段")
                return 1
            log(f"警告: 同 cwd 項目 {item['name']} ({item['address']}) 清除失敗，禁止重建該名稱")
            blocked_names.add(item["name"])
            has_error = True

    # Refresh pre-create snapshot strictly if Stage 1 performed any changes, and
    # re-verify whole-set conflict freedom (catches new cross-cwd/unmanaged items created mid-clear).
    current_addresses = {t["address"] for t in snap["terminals"]}
    if ordered_clear:
        post_clear_snap, post_err = query_target_snapshot(call_timeout=5.0, enrich_managed=True)
        if post_err is not None or post_clear_snap["hidden_finished"] != 0:
            reason = post_err if post_err is not None else f"hidden_finished={post_clear_snap['hidden_finished']} != 0"
            log(f"錯誤: 階段一清除後無法取得完整快照以驗證清除狀態 ({reason})，中止並不進入建立階段")
            return 1
        post_addrs = {t["address"] for t in post_clear_snap["terminals"]}
        lingering_cross = [i["address"] for i in ordered_clear if i["is_cross_cwd"] and i["address"] in post_addrs]
        if lingering_cross:
            log(f"錯誤: 階段一後跨 cwd / 非受管項目仍存在 ({', '.join(lingering_cross)})，中止並不進入建立階段")
            return 1
        post_conflicts = []
        for t in post_clear_snap["terminals"]:
            tname = t.get("name")
            if tname in MANAGED_NAMES and not is_managed_same_cwd(t):
                post_conflicts.append(f"{tname} ({t['address']}, state={t['state']}, cwd={t['cwd']})")
        if post_conflicts:
            log("錯誤: 階段一清除後偵測到新的跨 cwd / 非受管同名衝突，中止並不進入建立階段:")
            for pc in post_conflicts:
                log(f"  - {pc}")
            return 1
        current_addresses = post_addrs

    # 6. Stage 2 — Create Phase.
    expected_live_names = set(kept_live_names)
    newly_created_addrs = {}

    for spec in MANAGED_SPECS:
        name = spec["name"]
        role = spec["role"]
        if name in kept_live_names:
            log(f"已存在同 cwd 受管 live terminal，略過: {name}")
            continue
        if name in blocked_names:
            log(f"警告: {name} 於階段一清除失敗，略過建立")
            continue
        if not tool_available[name]:
            log(f"警告: 目標 Core 缺少工具 ({'/'.join(spec['tools'])})，降級略過: {name}")
            continue

        pre_addrs = set(current_addresses)
        run_cmd = [
            HC_BIN, "run", "--bg", "--no-parent", "--no-notify",
            "--name", name,
        ] + ON_ARGS + [
            "--cwd", TARGET_CWD,
            "--label", "managed_by=init-workspace",
            "--label", f"role={role}",
            "--label", f"workspace_cwd={TARGET_CWD}",
        ]
        if name != "shell":
            run_cmd += ["--", resolved_bins[name]] + spec["args"]

        log(f"建立 terminal: {name}" + (f" ({resolved_bins[name]})" if name != "shell" else " (Core 預設 shell)"))
        rc, out, err = run_with_timeout(run_cmd, call_timeout=10.0)
        created_addr = None

        if rc == 124:
            log(f"警告: hc run {name} 本機逾時 (124)，重查完整清單進行對帳（絕不盲目重送）...")
            rec_snap, rec_err = query_target_snapshot(call_timeout=5.0, enrich_managed=True)
            if rec_err is not None or rec_snap["hidden_finished"] != 0:
                log(f"錯誤: hc run {name} 逾時後無法對帳 ({rec_err or 'hidden_finished != 0'})")
                has_error = True
                continue
            current_addresses = {t["address"] for t in rec_snap["terminals"]}
            for t in rec_snap["terminals"]:
                labels = t.get("labels") or {}
                if (
                    t["state"] == "live"
                    and t.get("name") == name
                    and t["address"] not in pre_addrs
                    and labels.get("managed_by") == "init-workspace"
                    and labels.get("role") == role
                    and norm_cwd(t["cwd"]) == norm_cwd(TARGET_CWD)
                    and norm_cwd(labels.get("workspace_cwd", "")) == norm_cwd(TARGET_CWD)
                ):
                    created_addr = t["address"]
                    break
            if created_addr:
                log(f"對帳確認: {name} 已成功建立 ({created_addr})")
            else:
                log(f"錯誤: 對帳未發現符合標籤與 cwd 之新建 live terminal: {name}")
                has_error = True
                continue
        elif rc != 0:
            log(f"錯誤: hc run {name} 失敗 (exit={rc}" + (f", {err.strip()}" if err.strip() else "") + ")")
            has_error = True
            continue
        else:
            # Parse created address from JSON output when available.
            if out.strip():
                try:
                    ro = json.loads(out)
                    if isinstance(ro, dict) and isinstance(ro.get("address"), str) and ro["address"]:
                        created_addr = ro["address"]
                except Exception:
                    pass
            if not created_addr:
                # Resolve newly created address via ls
                post_run_snap, post_run_err = query_target_snapshot(call_timeout=5.0, enrich_managed=False)
                if post_run_err is None:
                    current_addresses = {t["address"] for t in post_run_snap["terminals"]}
                    for t in post_run_snap["terminals"]:
                        if t["state"] == "live" and t.get("name") == name and t["address"] not in pre_addrs:
                            created_addr = t["address"]
                            break
            if created_addr:
                current_addresses.add(created_addr)

        expected_live_names.add(name)
        if created_addr:
            newly_created_addrs[name] = created_addr

        # OpenSpec auto-open navigation right after creating openspec terminal.
        if name == "openspec" and created_addr:
            nav_ok = auto_open_openspec_tasks(created_addr, probed_tools.get("openspec"))
            if not nav_ok:
                has_error = True

    # 7. Final Snapshot & Strict Consistency Verification.
    final_snap, final_err = query_target_snapshot(call_timeout=5.0, enrich_managed=True)
    if final_err is not None or final_snap["hidden_finished"] != 0:
        reason = final_err if final_err is not None else f"hidden_finished={final_snap['hidden_finished']} != 0"
        log(f"錯誤: 結果未驗證 — 無法取得或驗證最終 hc ls 快照 ({reason})")
        return 1

    log("最終目標 terminals 快照:")
    for t in final_snap["terminals"]:
        log(f"  - {t['address']} name={t.get('name') or '-'} state={t['state']} cwd={t['cwd']}")

    # Verify exact managed set consistency (no unmanaged/cross-cwd, no stale finished, no duplicate/extra live).
    final_managed_live = set()
    consistency_errors = []
    for t in final_snap["terminals"]:
        tname = t.get("name")
        if tname not in MANAGED_NAMES:
            continue
        if not is_managed_same_cwd(t):
            consistency_errors.append(
                f"偵測到異常或延遲生效之非預期項目: {tname} ({t['address']}, state={t['state']}, cwd={t['cwd']})"
            )
            continue
        if t["state"] == "finished":
            consistency_errors.append(
                f"偵測到未清理或提前結束之同 cwd 受管 finished 記錄: {tname} ({t['address']})"
            )
            continue
        if t["state"] == "live":
            if tname in final_managed_live:
                consistency_errors.append(
                    f"偵測到重複之同 cwd 受管 live terminal: {tname} ({t['address']})"
                )
            elif tname not in expected_live_names:
                consistency_errors.append(
                    f"偵測到非預期之額外同 cwd 受管 live terminal: {tname} ({t['address']})"
                )
            else:
                final_managed_live.add(tname)

    for exp_name in sorted(expected_live_names):
        if exp_name not in final_managed_live:
            consistency_errors.append(f"預期為 live 之受管 terminal 未出現於最終快照: {exp_name}")

    if consistency_errors:
        log("錯誤: 結果未驗證 — 最終快照核對發現不一致:")
        for ce in consistency_errors:
            log(f"  - {ce}")
        return 1

    if has_error:
        log("警告: 工作區未完整初始化（部分操作失敗或逾時），回傳非零退出碼")
        return 1

    log(f"完成: 已就緒 {len(final_managed_live)} 個受管 live terminals ({', '.join(sorted(final_managed_live))})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
