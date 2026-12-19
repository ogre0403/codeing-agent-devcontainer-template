#!/usr/bin/env bash
# init-workspace.sh — 初始化 herdr-core (hc 0.1.23) 標準具名背景 terminals 與共享三 tab 佈局
#
# 管理 6 個具名背景 terminals（皆附帶 managed_by=init-workspace、role、workspace_cwd、herdr.* labels）：
#   1. opencode    — opencode --auto
#   2. codex       — codex --dangerously-bypass-approvals-and-sandbox
#   3. file-viewer — herdr-file-viewer（直接讀取 $XDG_CONFIG_HOME/herdr-file-viewer/config.toml）
#   4. openspec    — herdr-openspec ui（可依目標 cwd 自動開啟第一個 active change 的 tasks 分頁）
#   5. git         — 依序嘗試 git-igitt / git-igtii / git-graph
#   6. shell       — 無 argv 啟動，套用 Core config.toml 的 shell 設定（/bin/zsh -l）
#
# 共享客戶端佈局（同步寫入目標 Core 的 `herdr-app` JSON document，供 `hc-tui` 與 `herdr-app` 共用）：
#   - Tab 1（① agents）     : 水平分割 row（opencode 2.0 : codex 1.0）
#   - Tab 2（② plugins+git）: 垂直分割 column（上列 2.0 : 下方 git 1.0；上列水平 row tree 0.76 : openspec 0.24）
#   - Tab 3（③ shell）      : 單一 pane（shell）
#
# 特性：
#   - 依目標 Core 解析後之 canonical --cwd 隔離多工作區並存（`--name <role>-<cwd_hash16>` + `workspace_cwd`）
#   - 零變更前置預檢（含 `hc connect` 本機閘道能力與目標唯讀 `doc.get("herdr-app")` 型別／所有權／1024 上限預檢）
#   - 兩階段重建（階段一每筆重驗後清除、階段二建立）+ 階段三版本化 CAS `doc.set("herdr-app")`、最小變更 `hc label` 與雙邊讀回驗證
#   - 單進程持鎖（FD 9，flock / python3 fcntl.flock 共用鎖檔，子程序關 FD 9）
#   - 跨平台單調時鐘絕對截止時間逾時包裝（不依賴 GNU timeout）
#   - 完全無副作用的 --dry-run（零呼叫 hc、零鎖檔、零日誌，優先於 agent 靜默模式）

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

初始化 herdr-core 目標工作目錄（依目標 Core 解析之 canonical --cwd 隔離並存）的 6 個受管背景
terminals（名稱 `<role>-<cwd_hash16>`），並以 CAS 同步寫入目標機器的共享 `herdr-app` document
（三 tab 佈局）與 `herdr.*` terminal labels，使 `hc-tui` 與 `herdr-app` 收斂至一致的工作區配置：
  - Tab 1（① agents）     : row（opencode 2.0 : codex 1.0）
  - Tab 2（② plugins+git）: column（上列 2.0 [row: tree 0.76 : openspec 0.24] : 下方 git 1.0）
  - Tab 3（③ shell）      : 單一 pane（shell）

可在同一 `(machine, session)` 針對不同目錄重複執行以建立並存的多個獨立工作區。

Options:
  --cwd PATH               目標工作目錄（預設: $PWD）
  --on MACHINE             在已加入的遠端 herdr-core 機器上初始化（見 `hc machine ls`）
  --session NAME           切換本機 herdr-core session（透過 HC_SESSION 環境變數）
  --reset                  僅重建目標 cwd 之受管 terminals，並換發該 cwd 全新 `tb<32hex>`
                           tab IDs 以還原 `hc-tui` 舊 tab 層級佈局／比例覆寫（保留同 cwd
                           `sp<32hex>` 與其他 cwd 受管工作區；搭配 --force 可清除同 cwd
                           可辨識損毀／重複記錄及直接佔用目標 `--name` 之非受管衝突，
                           絕不刪除其他健康 cwd 受管工作區）
  --force                  僅可搭配 --reset 使用；單獨使用回傳退出碼 2
  --dry-run                完全無副作用的條件式預覽（零呼叫 hc、零鎖檔、零寫檔）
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

# Preserve raw CWD segments (symlinks, '.', '..') without lexical normpath; target Core anchors & resolves canonical_cwd at runtime.

# --- Zero-side-effect --dry-run (runs BEFORE agent log creation; ZERO file writes & ZERO hc calls) -
if [ "$DRY_RUN" = true ]; then
  _target_desc="local (session=${EFFECTIVE_SESSION})"
  _on_preview=""
  _doc_on_preview=""
  _addr_prefix=""
  if [ -n "$MACHINE" ]; then
    _target_desc="remote (machine=${MACHINE})"
    _on_preview=" --on ${MACHINE}"
    _doc_on_preview=", on=\"${MACHINE}\""
    _addr_prefix="${MACHINE}/"
  fi

  {
    printf '[dry-run] 條件式預覽（零呼叫 hc、零鎖檔、零寫檔，實際執行將先完成整組預檢與工具解析）\n'
    printf '[dry-run] 目標: %s | raw_cwd: %s | reset=%s force=%s\n' "$_target_desc" "$CWD" "$RESET" "$FORCE"
    printf '[dry-run] 名稱與路徑說明: 實際目標名稱為 <role>-<cwd_hash16>（<cwd_hash16> = sha256(canonical_cwd)[:16]）；權威 canonical_cwd 與 <cwd_hash16> 於實際執行時由目標 Core 解析（此處僅以占位符預覽，不執行任何本機或遠端解析）\n'
    printf '[dry-run] 預檢工具與目錄: %s exec%s --cwd %q --timeout 5 -- python3 -c <probe>\n' "$HC_BIN" "$_on_preview" "$CWD"
    printf '[dry-run] 前置唯讀文件預檢: %s connect -> hello({"framed": false}) + doc.get("herdr-app"%s)（檢核完整已知解碼欄位型別、受管所有權、hc-tui 前 1024 spaces 索引／總空間 <= 1024 上限與跨 space 引用衝突；完整保留其他 cwd 受管工作區）\n' \
      "$HC_BIN" "$_doc_on_preview"
    if [ "$RESET" = true ]; then
      if [ "$FORCE" = true ]; then
        printf '[dry-run] 階段一（條件式清除目標 cwd 受管／可辨識損毀重複記錄及直接佔用目標 --name 之非受管衝突，絕不清除其他健康 cwd 工作區）: 每筆前重驗引用／標籤／路徑基準後執行 %s kill %s<address> -> %s rm %s<address>\n' \
          "$HC_BIN" "$_addr_prefix" "$HC_BIN" "$_addr_prefix"
      else
        printf '[dry-run] 階段一（條件式清除目標 cwd 合格受管項目，保留其他 cwd 工作區）: 每筆前重驗引用／標籤／路徑基準後執行 %s kill %s<address> -> %s rm %s<address>\n' \
          "$HC_BIN" "$_addr_prefix" "$HC_BIN" "$_addr_prefix"
      fi
    else
      printf '[dry-run] 階段一（條件式清理目標 cwd 受管 finished 記錄，保留其他 cwd 工作區）: 每筆前重驗引用／標籤／路徑基準後執行 %s rm %s<address>\n' "$HC_BIN" "$_addr_prefix"
    fi
    printf '[dry-run] 階段二（條件式建立 6 個目標 cwd 具名背景 terminals；先帶 herdr.seen=0 與 herdr.title，不預先帶 herdr.space/herdr.tab；以下 --cwd 於實際執行時會先經目標 Core 錨定與解析為 canonical_cwd）:\n'
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name opencode-<cwd_hash16>%s --cwd %q --label managed_by=init-workspace --label role=opencode --label workspace_cwd=<canonical_cwd> --label herdr.seen=0 --label herdr.title=opencode -- <resolved-opencode> --auto\n' \
      "$HC_BIN" "$_on_preview" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name codex-<cwd_hash16>%s --cwd %q --label managed_by=init-workspace --label role=codex --label workspace_cwd=<canonical_cwd> --label herdr.seen=0 --label herdr.title=codex -- <resolved-codex> --dangerously-bypass-approvals-and-sandbox\n' \
      "$HC_BIN" "$_on_preview" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name file-viewer-<cwd_hash16>%s --cwd %q --label managed_by=init-workspace --label role=file-viewer --label workspace_cwd=<canonical_cwd> --label herdr.seen=0 --label herdr.title=tree -- <resolved-herdr-file-viewer>\n' \
      "$HC_BIN" "$_on_preview" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name openspec-<cwd_hash16>%s --cwd %q --label managed_by=init-workspace --label role=openspec --label workspace_cwd=<canonical_cwd> --label herdr.seen=0 --label herdr.title=openspec -- <resolved-herdr-openspec> ui\n' \
      "$HC_BIN" "$_on_preview" "$CWD"
    if [ "$OPENSPEC_AUTO_OPEN" = "true" ]; then
      printf '[dry-run]   (條件式 openspec 導覽) %s exec%s --cwd %q --timeout 5 -- <resolved-openspec> list --json\n' \
        "$HC_BIN" "$_on_preview" "$CWD"
      printf '[dry-run]   (若 active_count > 0，10s 絕對截止) %s read %s<openspec-id> --lines 30 && %s keys %s<openspec-id> j / enter / %s\n' \
        "$HC_BIN" "$_addr_prefix" "$HC_BIN" "$_addr_prefix" "$OPENSPEC_TASKS_TAB"
    else
      printf '[dry-run]   (openspec 自動導覽已停用: --no-openspec-auto-open)\n'
    fi
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name git-<cwd_hash16>%s --cwd %q --label managed_by=init-workspace --label role=git --label workspace_cwd=<canonical_cwd> --label herdr.seen=0 --label herdr.title=git -- <resolved-git-igitt|git-igtii|git-graph>\n' \
      "$HC_BIN" "$_on_preview" "$CWD"
    printf '[dry-run]   %s run --bg --no-parent --no-notify --name shell-<cwd_hash16>%s --cwd %q --label managed_by=init-workspace --label role=shell --label workspace_cwd=<canonical_cwd> --label herdr.seen=0 --label herdr.title=shell\n' \
      "$HC_BIN" "$_on_preview" "$CWD"
    printf '[dry-run] 階段三（條件式同步目標 cwd 共享 herdr-app document 與補標，20s 共用截止／最多 8 次 CAS 提交；保留其他 cwd 工作區）:\n'
    printf '[dry-run]   doc.get("herdr-app"%s) -> CAS doc.set("herdr-app"%s) 原位更新或新增目標 cwd space 寫入三 tab 標準佈局（無 --reset 且嚴格吻合時跳過寫入）:\n' \
      "$_doc_on_preview" "$_doc_on_preview"
    printf '[dry-run]     Tab 1 (① agents)     : row [ opencode (weight 2.0) | codex (weight 1.0) ]\n'
    printf '[dry-run]     Tab 2 (② plugins+git): column [ upper row (weight 2.0): tree (0.76) | openspec (0.24) ; lower: git (weight 1.0) ]\n'
    printf '[dry-run]     Tab 3 (③ shell)      : row [ shell ]\n'
    if [ "$RESET" = true ]; then
      printf '[dry-run]   (--reset 模式) 僅對目標 cwd 換發全新 tb<32hex> tab IDs 以避開並還原 hc-tui 舊 tab 層級覆寫（同 cwd 保留既有合法 sp<32hex>；其他 cwd 工作區完全不變）\n'
    fi
    printf '[dry-run]   最小變更補標: %s label %s<address> herdr.space=<sp-id> herdr.tab=<tb-id> [herdr.title=<title>] [無效時補 herdr.seen=0]\n' \
      "$HC_BIN" "$_addr_prefix"
    printf '[dry-run]   最終雙邊讀回驗證: doc.get("herdr-app"%s) + %s ls --all --json + %s ls --all --label managed_by=init-workspace --json（純佈局/標籤漂移最多 1 輪有界再收斂）\n' \
      "$_doc_on_preview" "$HC_BIN" "$HC_BIN"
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
  _IW_LOCK_KEY="remote:${EFFECTIVE_SESSION}:${MACHINE}"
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
export _IW_CALLER_PWD="$PWD"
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
import copy
import fcntl
import hashlib
import json
import math
import os
import posixpath
import re
import secrets
import select
import signal
import stat
import struct
import subprocess
import sys
import time

HC_BIN = os.environ["_IW_HC_BIN"]
MACHINE = os.environ["_IW_MACHINE"]
RAW_TARGET_CWD = os.environ["_IW_CWD"]
CALLER_PWD = os.environ.get("_IW_CALLER_PWD", "")
TARGET_CWD = RAW_TARGET_CWD
ANCHORED_TARGET_CWD = ""
CANONICAL_CWD = ""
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
STAGE3_BUDGET = float(os.environ.get("INIT_WORKSPACE_STAGE3_TIMEOUT", "20.0"))
STAGE3_MAX_COMMITS = 8

MANAGED_SPECS = [
    {"name": "opencode",    "role": "opencode",    "title": "opencode", "tools": ["opencode"],                          "args": ["--auto"]},
    {"name": "codex",       "role": "codex",       "title": "codex",    "tools": ["codex"],                             "args": ["--dangerously-bypass-approvals-and-sandbox"]},
    {"name": "file-viewer", "role": "file-viewer", "title": "tree",     "tools": ["herdr-file-viewer"],                 "args": []},
    {"name": "openspec",    "role": "openspec",    "title": "openspec", "tools": ["herdr-openspec"],                    "args": ["ui"]},
    {"name": "git",         "role": "git",         "title": "git",      "tools": ["git-igitt", "git-igtii", "git-graph"], "args": []},
    {"name": "shell",       "role": "shell",       "title": "shell",    "tools": [],                                    "args": []},
]
MANAGED_NAMES = {s["name"] for s in MANAGED_SPECS}
MANAGED_ROLES = {s["role"] for s in MANAGED_SPECS}
ROLE_TITLES = {s["role"]: s["title"] for s in MANAGED_SPECS}
MANAGED_NAME_HASH_RE = re.compile(
    r"^(" + "|".join(re.escape(r) for r in sorted(MANAGED_ROLES, key=len, reverse=True)) + r")-[0-9a-f]{16}$"
)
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


def cwd_hash16(canonical_cwd: str) -> str:
    return hashlib.sha256(canonical_cwd.encode("utf-8")).hexdigest()[:16]


def target_name_for_role(role: str, canonical_cwd: str) -> str:
    return f"{role}-{cwd_hash16(canonical_cwd)}"


def build_target_names(canonical_cwd: str) -> tuple[dict[str, str], dict[str, str], set[str]]:
    by_role = {spec["role"]: target_name_for_role(spec["role"], canonical_cwd) for spec in MANAGED_SPECS}
    to_role = {v: k for k, v in by_role.items()}
    return by_role, to_role, set(by_role.values())


def parse_role_from_name(name: str | None) -> str | None:
    if not isinstance(name, str) or not name:
        return None
    if name in MANAGED_ROLES:
        return name
    m = MANAGED_NAME_HASH_RE.fullmatch(name)
    if m:
        return m.group(1)
    return None


def resolved_or_norm(path: str, path_info: dict | None = None) -> str:
    if not path:
        return ""
    if path_info is not None and path in path_info:
        info = path_info[path]
        if info["kind"] == "existing_dir":
            return info["resolved"]
        return norm_cwd(path)
    return norm_cwd(path)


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


U64_MAX = (1 << 64) - 1
RPC_STDERR_CAP = 64 * 1024
RPC_LINE_CAP = 2 * 1024 * 1024
RPC_DEFAULT_TIMEOUT = 5.0
RPC_CLOSE_GRACE = 0.3


def is_strict_u64(v) -> bool:
    return isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= U64_MAX


def _reject_json_constant(token: str):
    raise ValueError(f"非標準 JSON 常數不被允許: {token}")


def _parse_finite_float(s: str) -> float:
    fv = float(s)
    if not math.isfinite(fv):
        raise ValueError(f"浮點數溢位超出有限範圍: {s}")
    return fv


class HcRpcError(Exception):
    def __init__(
        self,
        kind: str,
        message: str,
        code=None,
        data=None,
        stderr_text: str = "",
        is_local_timeout: bool = False,
    ):
        super().__init__(message)
        self.kind = kind
        self.message = message
        self.code = code
        self.data = data
        self.stderr_text = stderr_text
        self.is_local_timeout = is_local_timeout


class HcRpcClient:
    """Non-blocking, bounded-deadline plain-text JSON-RPC 2.0 client over `hc connect`."""

    def __init__(
        self,
        hc_bin: str | None = None,
        default_timeout: float = RPC_DEFAULT_TIMEOUT,
        hard_deadline: float | None = None,
        auto_hello: bool = True,
    ):
        self.hc_bin = hc_bin or HC_BIN
        self.default_timeout = float(default_timeout)
        self.hard_deadline = float(hard_deadline) if hard_deadline is not None else None
        self.auto_hello = auto_hello
        self.proc: subprocess.Popen | None = None
        self._next_id = 1
        self._stdout_buf = bytearray()
        self._stderr_buf = bytearray()
        self._stderr_eof = False
        self._stdout_eof = False
        self._stdin_closed = False
        self._closed = False
        self._tainted = False
        self.hello_result: dict | None = None

    def _effective_deadline(self, call_timeout: float | None, hard_deadline: float | None) -> float:
        now = time.monotonic()
        ct = self.default_timeout if call_timeout is None else float(call_timeout)
        end = now + ct
        if self.hard_deadline is not None and self.hard_deadline < end:
            end = self.hard_deadline
        if hard_deadline is not None and float(hard_deadline) < end:
            end = float(hard_deadline)
        return end

    def start(self) -> None:
        if self.proc is not None:
            return
        end = self._effective_deadline(self.default_timeout, self.hard_deadline)
        if time.monotonic() >= end:
            raise HcRpcError("timeout", "已達截止時間，未啟動 hc connect", is_local_timeout=True)
        try:
            self.proc = subprocess.Popen(
                [self.hc_bin, "connect"],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                bufsize=0,
                start_new_session=True,
                close_fds=True,
            )
        except OSError as exc:
            raise HcRpcError("spawn", f"啟動 hc connect 失敗: {exc}") from exc

        for stream in (self.proc.stdin, self.proc.stdout, self.proc.stderr):
            if stream is not None:
                os.set_blocking(stream.fileno(), False)

    def __enter__(self) -> "HcRpcClient":
        self.start()
        if self.auto_hello:
            try:
                self.hello_result = self.hello(hard_deadline=self.hard_deadline)
            except Exception:
                self.close()
                raise
        return self

    def __exit__(self, exc_type, exc, tb) -> bool:
        self.close()
        return False

    def stderr_text(self) -> str:
        return self._stderr_buf.decode("utf-8", errors="replace").strip()

    def _drain_stderr(self, deadline: float | None = None, max_reads: int = 4) -> None:
        if self._stderr_eof or self.proc is None or self.proc.stderr is None:
            return
        fd = self.proc.stderr.fileno()
        for _ in range(max_reads):
            if deadline is not None and time.monotonic() >= deadline:
                break
            try:
                chunk = os.read(fd, 65536)
            except BlockingIOError:
                break
            except InterruptedError:
                continue
            except OSError:
                self._stderr_eof = True
                break
            if not chunk:
                self._stderr_eof = True
                break
            rem = RPC_STDERR_CAP - len(self._stderr_buf)
            if rem > 0:
                self._stderr_buf.extend(chunk[:rem])

    def _close_stdin(self) -> None:
        if not self._stdin_closed and self.proc is not None and self.proc.stdin is not None:
            self._stdin_closed = True
            try:
                self.proc.stdin.close()
            except OSError:
                pass

    @staticmethod
    def _pg_alive(pgid: int) -> bool:
        try:
            os.killpg(pgid, 0)
            return True
        except ProcessLookupError:
            return False
        except PermissionError:
            return True
        except OSError:
            return False

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        proc = self.proc
        if proc is None:
            return
        pgid = proc.pid
        cleanup_deadline = time.monotonic() + RPC_CLOSE_GRACE
        try:
            self._close_stdin()
            if proc.poll() is None:
                grace_eof = min(0.1, max(0.0, cleanup_deadline - time.monotonic()))
                try:
                    proc.wait(timeout=grace_eof)
                except subprocess.TimeoutExpired:
                    pass
            if proc.poll() is None or self._pg_alive(pgid):
                try:
                    os.killpg(pgid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                except OSError:
                    pass
                if proc.poll() is None:
                    rem = max(0.0, cleanup_deadline - time.monotonic())
                    try:
                        proc.wait(timeout=rem)
                    except subprocess.TimeoutExpired:
                        pass
                while self._pg_alive(pgid) and time.monotonic() < cleanup_deadline:
                    time.sleep(min(0.02, max(0.0, cleanup_deadline - time.monotonic())))
            if proc.poll() is None or self._pg_alive(pgid):
                try:
                    os.killpg(pgid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                except OSError:
                    pass
                if proc.poll() is None:
                    try:
                        proc.wait()
                    except Exception:
                        pass
        finally:
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                if stream is not None:
                    try:
                        stream.close()
                    except OSError:
                        pass

    def _call(
        self,
        method: str,
        params: dict,
        call_timeout: float | None = None,
        hard_deadline: float | None = None,
    ):
        if self._closed or self._tainted or self.proc is None:
            raise HcRpcError("protocol", f"RPC 連線已關閉或不可用，無法呼叫 {method}")

        effective_end = self._effective_deadline(call_timeout, hard_deadline)
        if time.monotonic() >= effective_end:
            raise HcRpcError("timeout", f"RPC {method} 已達截止時間，未發送新請求", is_local_timeout=True)

        req_id = self._next_id
        self._next_id += 1
        try:
            payload = (
                json.dumps(
                    {"jsonrpc": "2.0", "id": req_id, "method": method, "params": params},
                    separators=(",", ":"),
                    allow_nan=False,
                )
                + "\n"
            ).encode("utf-8")
        except (TypeError, ValueError) as exc:
            raise HcRpcError("protocol", f"RPC {method} 請求無法序列化為標準 JSON: {exc}") from exc

        stdin_fd = self.proc.stdin.fileno()
        stdout_fd = self.proc.stdout.fileno()
        stderr_fd = self.proc.stderr.fileno()
        write_offset = 0

        while True:
            nl_idx = self._stdout_buf.find(b"\n")
            if (nl_idx == -1 and len(self._stdout_buf) > RPC_LINE_CAP) or (
                nl_idx != -1 and nl_idx > RPC_LINE_CAP
            ):
                self._tainted = True
                raise HcRpcError("protocol", f"RPC {method} 單行回應超過 {RPC_LINE_CAP} 位元組上限")

            # Check if we already buffered a full line after sending the full request.
            if write_offset >= len(payload):
                if nl_idx != -1:
                    if time.monotonic() >= effective_end:
                        self._drain_stderr(deadline=None, max_reads=1)
                        self._tainted = True
                        err_s = self.stderr_text()
                        raise HcRpcError(
                            "timeout",
                            f"RPC {method} 逾時" + (f" (stderr={err_s})" if err_s else ""),
                            stderr_text=err_s,
                            is_local_timeout=True,
                        )
                    raw_line = bytes(self._stdout_buf[:nl_idx])
                    del self._stdout_buf[: nl_idx + 1]
                    break
                if self._stdout_eof:
                    self._drain_stderr(deadline=None, max_reads=1)
                    self._tainted = True
                    err_s = self.stderr_text()
                    raise HcRpcError(
                        "eof",
                        f"RPC {method} 連線提早 EOF" + (f" (stderr={err_s})" if err_s else ""),
                        stderr_text=err_s,
                    )

            remaining = effective_end - time.monotonic()
            if remaining <= 0:
                self._drain_stderr(deadline=None, max_reads=1)
                self._tainted = True
                err_s = self.stderr_text()
                raise HcRpcError(
                    "timeout",
                    f"RPC {method} 逾時" + (f" (stderr={err_s})" if err_s else ""),
                    stderr_text=err_s,
                    is_local_timeout=True,
                )

            rlist = []
            # Stop reading stdout once a complete response line is already buffered (prevents unbounded growth).
            if not self._stdout_eof and nl_idx == -1:
                rlist.append(stdout_fd)
            if not self._stderr_eof:
                rlist.append(stderr_fd)
            wlist = [stdin_fd] if write_offset < len(payload) else []

            if not rlist and not wlist:
                self._tainted = True
                raise HcRpcError("eof", f"RPC {method} 無可讀寫通道")

            try:
                readable, writable, _ = select.select(rlist, wlist, [], remaining)
            except InterruptedError:
                continue

            if not readable and not writable:
                if time.monotonic() >= effective_end:
                    self._drain_stderr(deadline=None, max_reads=1)
                    self._tainted = True
                    err_s = self.stderr_text()
                    raise HcRpcError(
                        "timeout",
                        f"RPC {method} 逾時" + (f" (stderr={err_s})" if err_s else ""),
                        stderr_text=err_s,
                        is_local_timeout=True,
                    )
                continue

            if stderr_fd in readable:
                self._drain_stderr(deadline=effective_end, max_reads=4)

            if stdin_fd in writable and write_offset < len(payload):
                if time.monotonic() < effective_end:
                    try:
                        n = os.write(stdin_fd, payload[write_offset : write_offset + 65536])
                    except BlockingIOError:
                        n = 0
                    except InterruptedError:
                        n = 0
                    except OSError as exc:
                        self._drain_stderr(deadline=None, max_reads=1)
                        self._tainted = True
                        err_s = self.stderr_text()
                        raise HcRpcError(
                            "eof",
                            f"RPC {method} 寫入失敗: {exc}" + (f" (stderr={err_s})" if err_s else ""),
                            stderr_text=err_s,
                        ) from exc
                    if n < 0:
                        self._tainted = True
                        raise HcRpcError("eof", f"RPC {method} 寫入中斷")
                    write_offset += n

            if stdout_fd in readable and nl_idx == -1:
                if time.monotonic() < effective_end:
                    try:
                        chunk = os.read(stdout_fd, 65536)
                    except BlockingIOError:
                        chunk = None
                    except InterruptedError:
                        chunk = None
                    except OSError as exc:
                        self._drain_stderr(deadline=None, max_reads=1)
                        self._tainted = True
                        raise HcRpcError("eof", f"RPC {method} 讀取 stdout 失敗: {exc}") from exc
                    if chunk == b"":
                        self._stdout_eof = True
                    elif chunk:
                        self._stdout_buf.extend(chunk)

        if time.monotonic() < effective_end:
            self._drain_stderr(deadline=effective_end, max_reads=1)
        try:
            text_line = raw_line.decode("utf-8")
            msg = json.loads(text_line, parse_float=_parse_finite_float, parse_constant=_reject_json_constant)
        except Exception as exc:
            self._tainted = True
            raise HcRpcError("protocol", f"RPC {method} 回應非合法標準 UTF-8 JSON: {exc}") from exc

        if not isinstance(msg, dict):
            self._tainted = True
            raise HcRpcError("protocol", f"RPC {method} 回應非 JSON 物件")

        if msg.get("jsonrpc") != "2.0":
            self._tainted = True
            raise HcRpcError("protocol", f"RPC {method} 回應 jsonrpc 版本非 '2.0': {msg.get('jsonrpc')!r}")

        resp_id = msg.get("id")
        if not _is_strict_int(resp_id) or resp_id != req_id:
            self._tainted = True
            raise HcRpcError("protocol", f"RPC {method} 回應 id 不符 (expected={req_id}, got={resp_id!r})")

        has_result = "result" in msg
        has_error = "error" in msg
        if has_result == has_error:
            self._tainted = True
            raise HcRpcError(
                "protocol",
                f"RPC {method} 回應必須且僅能包含 result 或 error 其一 (has_result={has_result}, has_error={has_error})",
            )

        if has_error:
            err_obj = msg["error"]
            if not isinstance(err_obj, dict):
                self._tainted = True
                raise HcRpcError("protocol", f"RPC {method} error 欄位必須為物件: {err_obj!r}")
            code = err_obj.get("code")
            if not _is_strict_int(code):
                self._tainted = True
                raise HcRpcError("protocol", f"RPC {method} error.code 必須為整數: {code!r}")
            err_msg = err_obj.get("message")
            if not isinstance(err_msg, str):
                self._tainted = True
                raise HcRpcError("protocol", f"RPC {method} error.message 必須為字串: {err_msg!r}")
            data = err_obj.get("data")
            kind = "rpc_error"
            if isinstance(data, dict) and isinstance(data.get("kind"), str) and data["kind"]:
                kind = data["kind"]
            raise HcRpcError(
                kind,
                err_msg,
                code=code,
                data=data,
                stderr_text=self.stderr_text(),
            )

        return msg["result"]

    def hello(self, call_timeout: float | None = None, hard_deadline: float | None = None) -> dict:
        res = self._call("hello", {"framed": False}, call_timeout=call_timeout, hard_deadline=hard_deadline)
        if not isinstance(res, dict):
            raise HcRpcError("protocol", f"hello 回應 result 非物件: {res!r}")
        methods = res.get("methods")
        if not isinstance(methods, list) or not all(isinstance(m, str) for m in methods):
            raise HcRpcError("protocol", f"hello 回應缺少合法 methods 陣列: {methods!r}")
        if "doc.get" not in methods or "doc.set" not in methods:
            raise HcRpcError(
                "needs_update",
                "本機 herdr-core 閘道 hello.methods 未同時宣告 doc.get 與 doc.set，請升級 herdr-core (hc)",
            )
        return res

    def doc_get(
        self,
        name: str,
        on: str | None = None,
        call_timeout: float | None = None,
        hard_deadline: float | None = None,
    ):
        params = {"name": name}
        if on:
            params["on"] = on
        res = self._call("doc.get", params, call_timeout=call_timeout, hard_deadline=hard_deadline)
        if not isinstance(res, dict):
            raise HcRpcError("protocol", f"doc.get 回應 result 非物件: {res!r}")
        if "value" not in res:
            raise HcRpcError("protocol", "doc.get 回應缺少 'value' 鍵")
        if "version" not in res or not is_strict_u64(res["version"]):
            raise HcRpcError("protocol", f"doc.get 回應 version 非合法 u64: {res.get('version')!r}")
        return res["value"], res["version"]

    def doc_set(
        self,
        name: str,
        value,
        version: int,
        on: str | None = None,
        call_timeout: float | None = None,
        hard_deadline: float | None = None,
    ) -> int:
        if not is_strict_u64(version):
            raise HcRpcError("protocol", f"doc.set 呼叫端傳入非合法 u64 base version: {version!r}")
        params = {"name": name, "value": value, "version": version}
        if on:
            params["on"] = on
        res = self._call("doc.set", params, call_timeout=call_timeout, hard_deadline=hard_deadline)
        if not isinstance(res, dict):
            raise HcRpcError("protocol", f"doc.set 回應 result 非物件: {res!r}")
        new_ver = res.get("version")
        if "version" not in res or not is_strict_u64(new_ver):
            raise HcRpcError("protocol", f"doc.set 回應 version 非合法 u64: {new_ver!r}")
        if new_ver <= version:
            raise HcRpcError(
                "protocol",
                f"doc.set 回應 version 未嚴格前進 (new={new_ver}, base={version})",
            )
        return new_ver


# --- herdr-app@3b155aa document validation, deterministic layout & merge ---
F32_MAX = struct.unpack("<f", b"\xff\xff\x7f\x7f")[0]
HC_TUI_SPACE_LIMIT = 1024
MAX_NODE_DEPTH = 64
WEIGHT_TOLERANCE = 1e-3
SPACE_ID_RE = re.compile(r"^sp[0-9a-f]{32}$")
TAB_ID_RE = re.compile(r"^tb[0-9a-f]{32}$")
OPTION_KEY_RE = re.compile(r"^[a-z_][a-z0-9_]*$")
VALID_EDGES = {"top", "right", "bottom", "left"}
VALID_ALIGNS = {"start", "center", "end"}
VALID_FITS = {"cover", "contain"}
VALID_TITLEBARS = {"system", "none"}
CONTAINER_NODE_TYPES = {"row", "column", "stack"}
VALID_NODE_TYPES = {"block"} | CONTAINER_NODE_TYPES
OPTION_SET_ROOT_FIELDS = {
    "hidden", "size", "min", "max", "background", "border", "radius",
    "corners", "shadow", "padding", "focus", "gap", "divider", "font",
    "font_size", "font_weight", "font_weight_bold", "terminal_line_height",
    "terminal_cell_width", "terminal_scroll_speed", "ui_font",
    "terminal_padding", "terminal_opacity",
}
OPTION_SET_PANE_FIELDS = {
    "gap", "background", "shadow", "border", "focus", "focus_lone",
    "veil", "radius", "corners", "lone",
}
OPTION_SET_HEADER_FIELDS = {
    "height", "position", "reveal", "program_background",
}


def local_terminal_id(address: str, machine: str | None = None) -> str:
    m = MACHINE if machine is None else machine
    if m and address.startswith(f"{m}/"):
        return address[len(m) + 1 :]
    return address


def is_valid_herdr_seen(val) -> bool:
    """Pure-string validator 100% equivalent to Rust `str::parse::<u64>()`
    (accepts optional single leading '+', ASCII digits 0..=2^64-1, immune to int_max_str_digits)."""
    if not isinstance(val, str) or not val:
        return False
    s = val[1:] if val[0] == "+" else val
    if not s or not all("0" <= ch <= "9" for ch in s):
        return False
    stripped = s.lstrip("0") or "0"
    if len(stripped) < 20:
        return True
    if len(stripped) > 20:
        return False
    return stripped <= "18446744073709551615"


def json_exact_equal(a, b) -> bool:
    """JSON type-sensitive recursive equality: strictly distinguishes bool vs number,
    insensitive to dict key order, sensitive to list element order."""
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, (int, float)) and isinstance(b, (int, float)):
        return a == b
    if type(a) is not type(b):
        return False
    if isinstance(a, str):
        return a == b
    if isinstance(a, list):
        if len(a) != len(b):
            return False
        return all(json_exact_equal(x, y) for x, y in zip(a, b))
    if isinstance(a, dict):
        if a.keys() != b.keys():
            return False
        return all(json_exact_equal(a[k], b[k]) for k in a)
    return a == b


def _safe_float(v) -> float | None:
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    try:
        fv = float(v)
    except OverflowError:
        return None
    return fv if math.isfinite(fv) else None


def _is_finite_f32(v) -> bool:
    fv = _safe_float(v)
    return fv is not None and abs(fv) <= F32_MAX


def _node_children(node: dict) -> list:
    if node.get("type") in CONTAINER_NODE_TYPES:
        ch = node.get("children")
        if isinstance(ch, list):
            return ch
    return []


def _is_u16(v) -> bool:
    return isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= 65535


def _validate_line(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: Line 必須為物件"
    if "width" in v and not _is_finite_f32(v["width"]):
        return f"{path}.width: 必須為有限 f32（不可為 null）"
    if "color" in v and not isinstance(v["color"], str):
        return f"{path}.color: 必須為字串（不可為 null）"
    return None


def _validate_divider(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: Divider 必須為物件"
    if "width" in v and not _is_finite_f32(v["width"]):
        return f"{path}.width: 必須為有限 f32（不可為 null）"
    if "color" in v and not isinstance(v["color"], str):
        return f"{path}.color: 必須為字串（不可為 null）"
    for opt_k in ("hover", "active"):
        if opt_k in v and v[opt_k] is not None and not isinstance(v[opt_k], str):
            return f"{path}.{opt_k}: 必須為字串或 null"
    return None


def _validate_corners(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: Corners 必須為物件"
    if "radii" not in v or not isinstance(v["radii"], list) or len(v["radii"]) != 4:
        return f"{path}.radii: 必須為長度 4 之非負有限 f32 陣列"
    for i, r in enumerate(v["radii"]):
        if not _is_finite_f32(r) or float(r) < 0.0:
            return f"{path}.radii[{i}]: 必須為非負有限 f32"
    if "outside" not in v or not isinstance(v["outside"], str):
        return f"{path}.outside: 必填且必須為字串"
    return None


def _validate_background(v, path: str) -> str | None:
    if isinstance(v, str):
        return None
    if not isinstance(v, dict):
        return f"{path}: Background 必須為字串或 gradient/image 物件"
    # Untagged enum: Gradient { gradient: [String; 2], angle?: f32 } or Image { image: String, fit?: Fit }
    grad_ok = (
        "gradient" in v
        and isinstance(v["gradient"], list)
        and len(v["gradient"]) == 2
        and all(isinstance(c, str) for c in v["gradient"])
        and ("angle" not in v or _is_finite_f32(v["angle"]))
    )
    img_ok = (
        "image" in v
        and isinstance(v["image"], str)
        and ("fit" not in v or (isinstance(v["fit"], str) and v["fit"] in VALID_FITS))
    )
    if grad_ok or img_ok:
        return None
    return f"{path}: Background 不符合 Color/Gradient/Image 型別（angle/fit 不可為 null）"


def _validate_focus_look(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: FocusLook 必須為物件"
    if "border" in v and v["border"] is not None:
        err = _validate_line(v["border"], f"{path}.border")
        if err:
            return err
    if "background" in v and v["background"] is not None and not isinstance(v["background"], str):
        return f"{path}.background: 必須為字串或 null"
    return None


def _validate_header_content(v, path: str) -> str | None:
    if isinstance(v, str):
        return None
    if isinstance(v, dict) and "mod" in v and isinstance(v["mod"], str):
        return None
    return f"{path}: HeaderContent 必須為字串或含字串 mod 鍵之物件"


def _validate_header(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: Header 必須為物件"
    if "content" not in v:
        return f"{path}.content: 必填欄位缺失"
    err = _validate_header_content(v["content"], f"{path}.content")
    if err:
        return err
    for opt_s in ("reveal", "position"):
        if opt_s in v and v[opt_s] is not None and not isinstance(v[opt_s], str):
            return f"{path}.{opt_s}: 必須為字串或 null"
    if "height" in v and v["height"] is not None and not _is_finite_f32(v["height"]):
        return f"{path}.height: 必須為有限 f32 或 null"
    if "program_background" in v and not isinstance(v["program_background"], bool):
        return f"{path}.program_background: 必須為布林值（不可為 null）"
    return None


def _validate_pane_frame(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: PaneFrame 必須為物件"
    if "header" in v and v["header"] is not None:
        err = _validate_header(v["header"], f"{path}.header")
        if err:
            return err
    if "background" in v and v["background"] is not None:
        err = _validate_background(v["background"], f"{path}.background")
        if err:
            return err
    if "shadow" in v and v["shadow"] is not None and not isinstance(v["shadow"], str):
        return f"{path}.shadow: 必須為字串或 null"
    for lk in ("border", "focus"):
        if lk in v and v[lk] is not None:
            err = _validate_line(v[lk], f"{path}.{lk}")
            if err:
                return err
    if "focus_lone" in v and v["focus_lone"] is not None and not isinstance(v["focus_lone"], bool):
        return f"{path}.focus_lone: 必須為布林值或 null"
    for fk in ("veil", "radius", "gap"):
        if fk in v and v[fk] is not None and not _is_finite_f32(v[fk]):
            return f"{path}.{fk}: 必須為有限 f32 或 null"
    if "corners" in v and v["corners"] is not None:
        err = _validate_corners(v["corners"], f"{path}.corners")
        if err:
            return err
    if "lone" in v and not isinstance(v["lone"], bool):
        return f"{path}.lone: 必須為布林值（不可為 null）"
    return None


def _validate_content(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: Content 必須為物件"
    if "terminal" in v and isinstance(v["terminal"], str):
        return None
    if "mod" in v and isinstance(v["mod"], str):
        return None
    if ("tab" in v or "context" in v) and not ("tab" in v and "context" in v):
        tab_val = v["tab"] if "tab" in v else v["context"]
        if isinstance(tab_val, str):
            if "pane" not in v or v["pane"] is None:
                return None
            if _validate_pane_frame(v["pane"], f"{path}.pane") is None:
                return None
    if "agent" in v and isinstance(v["agent"], str):
        return None
    return f"{path}: Content 不符合 Terminal/Mod/Context/Agent 型別"


def _validate_float(v, path: str) -> str | None:
    if not isinstance(v, dict):
        return f"{path}: Float 必須為物件"
    if "id" not in v or not isinstance(v["id"], str):
        return f"{path}.id: 必填且必須為字串"
    if "content" not in v:
        return f"{path}.content: 必填欄位缺失"
    err = _validate_content(v["content"], f"{path}.content")
    if err:
        return err
    if "edge" in v and (not isinstance(v["edge"], str) or v["edge"] not in VALID_EDGES):
        return f"{path}.edge: 必須為 top/right/bottom/left（不可為 null）"
    if "align" in v and (not isinstance(v["align"], str) or v["align"] not in VALID_ALIGNS):
        return f"{path}.align: 必須為 start/center/end（不可為 null）"
    if "peek" in v and v["peek"] is not None and not _is_finite_f32(v["peek"]):
        return f"{path}.peek: 必須為有限 f32 或 null"
    if "hidden" in v and not isinstance(v["hidden"], bool):
        return f"{path}.hidden: 必須為布林值（不可為 null）"
    return None


def _validate_option_set_literal(field_path: list[str], value) -> str | None:
    field = field_path[-1]
    if value is None:
        return None

    def num_in(v, lo: float, hi: float) -> bool:
        fv = _safe_float(v)
        return fv is not None and lo <= fv <= hi

    def nonneg(v) -> bool:
        return num_in(v, 0.0, float(F32_MAX))

    if field in ("min", "max", "radius", "gap", "height"):
        if not nonneg(value):
            return "number is outside the allowed range"
    elif field in ("terminal_line_height", "terminal_cell_width", "terminal_scroll_speed"):
        if not num_in(value, -float(F32_MAX), float(F32_MAX)):
            return "number is outside the allowed range"
    elif field == "font_size":
        if not num_in(value, 6.0, 72.0):
            return "number is outside the allowed range"
    elif field in ("font_weight", "font_weight_bold"):
        if not num_in(value, 100.0, 900.0):
            return "number is outside the allowed range"
    elif field in ("terminal_opacity", "veil"):
        if not num_in(value, 0.0, 1.0):
            return "number is outside the allowed range"
    elif field in ("padding", "terminal_padding"):
        if isinstance(value, list):
            if not all(nonneg(x) for x in value):
                return "number is outside the allowed range"
        elif not nonneg(value):
            return "number is outside the allowed range"

    if not isinstance(value, dict):
        return None

    if "px" in value and not nonneg(value["px"]):
        return "px must be finite and nonnegative"
    if "weight" in value:
        wf = _safe_float(value["weight"])
        if wf is None or not (abs(wf) <= F32_MAX and wf > 0.0):
            return "weight must be finite and positive"
    if "angle" in value and not num_in(value["angle"], -float(F32_MAX), float(F32_MAX)):
        return "angle must be finite"
    if "width" in value and not nonneg(value["width"]):
        return "width must be finite and nonnegative"
    if field == "corners":
        radii = value.get("radii")
        if not isinstance(radii, list) or len(radii) != 4 or not all(nonneg(r) for r in radii):
            return "corner radii must be four finite nonnegative numbers"

    if field == "size" and len(value) == 1:
        allowed = {"px", "weight"}
    elif field == "background" and "gradient" in value:
        allowed = {"gradient", "angle"}
    elif field == "background" and "image" in value:
        allowed = {"image", "fit"}
    elif field == "border":
        allowed = {"width", "color"}
    elif field == "focus" and len(field_path) == 1:
        if "border" in value:
            err = _validate_option_set_literal(["border"], value["border"])
            if err:
                return err
        allowed = {"border", "background"}
    elif field == "focus":
        allowed = {"width", "color"}
    elif field == "corners":
        allowed = {"radii", "outside"}
    elif field == "divider":
        allowed = {"width", "color", "hover", "active"}
    else:
        return "invalid object"

    if not all(k in allowed for k in value):
        return "unknown field or incompatible fields"
    return None


def _read_option_set_fields(raw, parents: list[str], out_fields: list) -> str | None:
    if not isinstance(raw, dict):
        return "node fields must be an object" if not parents else f"{'.'.join(parents)} must be an object"
    for name, val in raw.items():
        pt = tuple(parents)
        is_branch = (
            (pt == () and name == "content")
            or (pt == ("content",) and name == "pane")
            or (pt == ("content", "pane") and name == "header")
        )
        is_allowed = (
            (pt == () and name in OPTION_SET_ROOT_FIELDS)
            or (pt == ("content", "pane") and name in OPTION_SET_PANE_FIELDS)
            or (pt == ("content", "pane", "header") and name in OPTION_SET_HEADER_FIELDS)
        )
        sub_path = parents + [name]
        if is_branch:
            if not isinstance(val, dict) or not val:
                return f"{'.'.join(sub_path)} must contain fields"
            err = _read_option_set_fields(val, sub_path, out_fields)
            if err:
                return err
        elif is_allowed:
            if val is None and name in ("hidden", "lone", "program_background"):
                return f"{'.'.join(sub_path)} must be a boolean"
            err = _validate_option_set_literal(sub_path, val)
            if err:
                return f"{'.'.join(sub_path)}: {err}"
            out_fields.append((sub_path, val))
        else:
            return f"field {'.'.join(sub_path)} cannot be set"
    return None


def _walk_nodes(node: dict):
    yield node
    for ch in _node_children(node):
        if isinstance(ch, dict):
            yield from _walk_nodes(ch)


def _validate_layout_options(opts, root_node: dict, path: str) -> str | None:
    if not isinstance(opts, dict):
        return f"{path}.options: 必須為物件（不可為 null）"
    all_nodes = list(_walk_nodes(root_node))
    for key, raw in opts.items():
        if not isinstance(key, str) or not OPTION_KEY_RE.fullmatch(key):
            return f"{path}.options[{key!r}]: option key must match ^[a-z_][a-z0-9_]*$"
        if key == "__proto__":
            return f"{path}.options[{key!r}]: option key __proto__ is reserved"
        if not isinstance(raw, dict) or not isinstance(raw.get("kind"), str):
            return f"{path}.options[{key!r}]: kind must be a string"
        kind = raw["kind"]
        valid_set_vals = None
        if kind == "switch":
            if "label" not in raw or not isinstance(raw["label"], str) or not raw["label"].strip():
                return f"{path}.options[{key!r}]: switch label invalid"
            if "description" in raw and raw["description"] is not None and not isinstance(raw["description"], str):
                return f"{path}.options[{key!r}]: description must be string or null"
            if "default" not in raw or not isinstance(raw["default"], bool):
                return f"{path}.options[{key!r}]: switch default must be bool"
            valid_set_vals = {"off", "on"}
        elif kind == "choice":
            if "label" not in raw or not isinstance(raw["label"], str) or not raw["label"].strip():
                return f"{path}.options[{key!r}]: choice label invalid"
            if "description" in raw and raw["description"] is not None and not isinstance(raw["description"], str):
                return f"{path}.options[{key!r}]: description must be string or null"
            if "default" not in raw or not isinstance(raw["default"], str):
                return f"{path}.options[{key!r}]: choice default must be str"
            choices = raw.get("choices")
            if not isinstance(choices, list) or not (2 <= len(choices) <= 6):
                return f"{path}.options[{key!r}]: choice needs 2..=6 choices"
            seen_vals = set()
            for ci, ch in enumerate(choices):
                if not isinstance(ch, dict):
                    return f"{path}.options[{key!r}].choices[{ci}]: must be object"
                cv = ch.get("value")
                cl = ch.get("label")
                if not isinstance(cv, str) or not cv.strip() or not isinstance(cl, str) or not cl.strip():
                    return f"{path}.options[{key!r}].choices[{ci}]: value and label must be non-empty strings"
                if cv in seen_vals:
                    return f"{path}.options[{key!r}]: duplicate choice value {cv!r}"
                seen_vals.add(cv)
            if raw["default"] not in seen_vals:
                return f"{path}.options[{key!r}]: default must be one of choice values"
            valid_set_vals = seen_vals

        if valid_set_vals is not None and "set" in raw:
            set_obj = raw["set"]
            if not isinstance(set_obj, dict):
                return f"{path}.options[{key!r}].set: must be an object"
            for sval, nodes_map in set_obj.items():
                if sval not in valid_set_vals:
                    return f"{path}.options[{key!r}].set: unknown value {sval!r}"
                if not isinstance(nodes_map, dict):
                    return f"{path}.options[{key!r}].set[{sval!r}]: must map node ids to fields"
                for nid, field_raw in nodes_map.items():
                    fields = []
                    ferr = _read_option_set_fields(field_raw, [], fields)
                    if ferr:
                        return f"{path}.options[{key!r}].set[{sval!r}][{nid!r}]: {ferr}"
                    matches = [n for n in all_nodes if nid and n.get("id", "") == nid]
                    if not matches:
                        return f"{path}.options[{key!r}].set[{sval!r}]: unknown node {nid!r}"
                    if len(matches) > 1:
                        return f"{path}.options[{key!r}].set[{sval!r}]: ambiguous node {nid!r}"
                    # Simulate Patch::edit against a shallow copy of target (without children/options).
                    patched = {
                        k: copy.deepcopy(v)
                        for k, v in matches[0].items()
                        if k not in ("children", "options")
                    }
                    if matches[0].get("type") in ("row", "column", "stack"):
                        patched["children"] = []
                    for fpath, fval in fields:
                        if len(fpath) > 1:
                            c = patched.get("content")
                            if not isinstance(c, dict) or not isinstance(c.get("pane"), dict):
                                return f"{path}.options[{key!r}].set[{sval!r}][{nid!r}]: content.pane requires existing pane style"
                        if len(fpath) == 4:
                            if not isinstance(patched["content"]["pane"].get("header"), dict):
                                return f"{path}.options[{key!r}].set[{sval!r}][{nid!r}]: content.pane.header requires existing header"
                        parent = patched
                        for seg in fpath[:-1]:
                            parent = parent[seg]
                        if fval is None:
                            parent.pop(fpath[-1], None)
                        else:
                            parent[fpath[-1]] = copy.deepcopy(fval)
                    perr = _validate_node(patched, is_root=True, depth=0, path=f"{path}.options[{key!r}].patch({nid})")
                    if perr:
                        return perr
    return None


def _validate_node(node, is_root: bool, depth: int, path: str) -> str | None:
    if depth > MAX_NODE_DEPTH:
        return f"{path}: 節點深度超過上限 {MAX_NODE_DEPTH}"
    if not isinstance(node, dict):
        return f"{path}: Node 必須為物件"

    # Required Kind tag (non-null)
    ntype = node.get("type")
    if not isinstance(ntype, str) or ntype not in VALID_NODE_TYPES:
        return f"{path}.type: 必填且必須為 block/row/column/stack"

    if ntype == "block":
        if "content" not in node:
            return f"{path}.content: block 必填 content"
        err = _validate_content(node["content"], f"{path}.content")
        if err:
            return err
    else:
        if "children" not in node or not isinstance(node["children"], list):
            return f"{path}.children: {ntype} 必填陣列 children"
        for i, ch in enumerate(node["children"]):
            err = _validate_node(ch, is_root=False, depth=depth + 1, path=f"{path}.children[{i}]")
            if err:
                return err
        if ntype == "stack":
            if "active" in node and node["active"] is not None and not isinstance(node["active"], str):
                return f"{path}.active: 必須為字串或 null"
            if "header" in node and node["header"] is not None:
                err = _validate_header(node["header"], f"{path}.header")
                if err:
                    return err

    # Non-Option fields with #[serde(default)] (explicit null REJECTED)
    if "id" in node and not isinstance(node["id"], str):
        return f"{path}.id: 必須為字串（不可為 null）"
    for bk in ("hidden", "window_drag", "window_blur"):
        if bk in node and not isinstance(node[bk], bool):
            return f"{path}.{bk}: 必須為布林值（不可為 null）"
    if "floating" in node:
        if not isinstance(node["floating"], list):
            return f"{path}.floating: 必須為陣列（不可為 null）"
        for i, fl in enumerate(node["floating"]):
            err = _validate_float(fl, f"{path}.floating[{i}]")
            if err:
                return err
    if "link_handlers" in node:
        if not isinstance(node["link_handlers"], list) or not all(isinstance(x, str) for x in node["link_handlers"]):
            return f"{path}.link_handlers: 必須為字串陣列（不可為 null）"

    # Custom decoder `options` (missing OK, explicit null REJECTED, child node REJECTED)
    if "options" in node:
        if not is_root:
            return f"{path}.options: options 僅允許於根節點"
        err = _validate_layout_options(node["options"], node, path)
        if err:
            return err

    # Option<T> fields (missing or explicit null OK; non-null strictly validated)
    if "cloned_from" in node and node["cloned_from"] is not None:
        cf = node["cloned_from"]
        if not isinstance(cf, dict) or not isinstance(cf.get("name"), str) or not isinstance(cf.get("version"), str):
            return f"{path}.cloned_from: 必須為含字串 name 與 version 之物件"

    if "size" in node and node["size"] is not None:
        sz = node["size"]
        if not isinstance(sz, dict) or not (
            ("px" in sz and _is_finite_f32(sz["px"]))
            or ("weight" in sz and _is_finite_f32(sz["weight"]))
        ):
            return f"{path}.size: 必須為 {{px: f32}} 或 {{weight: f32}}"

    for fk in ("min", "max", "radius", "gap"):
        if fk in node and node[fk] is not None and not _is_finite_f32(node[fk]):
            return f"{path}.{fk}: 必須為有限 f32 或 null"

    for obk in ("movable", "closable", "resizable"):
        if obk in node and node[obk] is not None and not isinstance(node[obk], bool):
            return f"{path}.{obk}: 必須為布林值或 null"

    for osk in ("title", "shadow", "preview", "terminal_menu", "toast"):
        if osk in node and node[osk] is not None and not isinstance(node[osk], str):
            return f"{path}.{osk}: 必須為字串或 null"

    if "titlebar" in node and node["titlebar"] is not None:
        if not isinstance(node["titlebar"], str) or node["titlebar"] not in VALID_TITLEBARS:
            return f"{path}.titlebar: 必須為 system/none 或 null"

    if "traffic_lights" in node and node["traffic_lights"] is not None:
        tl = node["traffic_lights"]
        if not isinstance(tl, list) or len(tl) != 2 or not all(_is_finite_f32(x) for x in tl):
            return f"{path}.traffic_lights: 必須為長度 2 之有限 f32 陣列或 null"

    if "padding" in node and node["padding"] is not None:
        pad = node["padding"]
        if not (
            _is_finite_f32(pad)
            or (isinstance(pad, list) and len(pad) == 2 and all(_is_finite_f32(x) for x in pad))
        ):
            return f"{path}.padding: 必須為有限 f32 或長度 2 之有限 f32 陣列"

    if "border" in node and node["border"] is not None:
        err = _validate_line(node["border"], f"{path}.border")
        if err:
            return err

    if "divider" in node and node["divider"] is not None:
        err = _validate_divider(node["divider"], f"{path}.divider")
        if err:
            return err

    if "corners" in node and node["corners"] is not None:
        if ntype == "block":
            return f"{path}.corners: block 節點禁止設定 corners"
        err = _validate_corners(node["corners"], f"{path}.corners")
        if err:
            return err

    if "background" in node and node["background"] is not None:
        err = _validate_background(node["background"], f"{path}.background")
        if err:
            return err

    if "focus" in node and node["focus"] is not None:
        err = _validate_focus_look(node["focus"], f"{path}.focus")
        if err:
            return err

    # Look flattened Option<T> fields
    if "theme" in node and node["theme"] is not None:
        th = node["theme"]
        if not (
            isinstance(th, str)
            or (isinstance(th, dict) and isinstance(th.get("light"), str) and isinstance(th.get("dark"), str))
        ):
            return f"{path}.theme: 必須為字串或 {{light: str, dark: str}}"

    if "colors" in node and node["colors"] is not None:
        cols = node["colors"]
        if not isinstance(cols, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in cols.items()):
            return f"{path}.colors: 必須為字串對字串映射"

    for lsk in ("font", "ui_font"):
        if lsk in node and node[lsk] is not None and not isinstance(node[lsk], str):
            return f"{path}.{lsk}: 必須為字串或 null"

    for lfk in ("font_size", "terminal_line_height", "terminal_cell_width", "terminal_scroll_speed", "terminal_opacity"):
        if lfk in node and node[lfk] is not None and not _is_finite_f32(node[lfk]):
            return f"{path}.{lfk}: 必須為有限 f32 或 null"

    for lwk in ("font_weight", "font_weight_bold"):
        if lwk in node and node[lwk] is not None and not _is_u16(node[lwk]):
            return f"{path}.{lwk}: 必須為 0..=65535 整數或 null"

    if "terminal_padding" in node and node["terminal_padding"] is not None:
        tp = node["terminal_padding"]
        if not isinstance(tp, list) or len(tp) != 2 or not all(_is_finite_f32(x) for x in tp):
            return f"{path}.terminal_padding: 必須為長度 2 之有限 f32 陣列或 null"

    return None


def _validate_tab_floating(floating, path: str) -> str | None:
    if not isinstance(floating, list):
        return f"{path}: tab.floating 必須為陣列"
    for i, entry in enumerate(floating):
        if not isinstance(entry, dict):
            return f"{path}[{i}]: tab.floating 元素必須為物件"
        if "pane" in entry:
            err = _validate_node(entry["pane"], is_root=False, depth=0, path=f"{path}[{i}].pane")
            if err:
                return err
            if "content" in entry:
                err = _validate_content(entry["content"], f"{path}[{i}].content")
                if err:
                    return err
        elif "content" in entry:
            err = _validate_float(entry, f"{path}[{i}]")
            if err:
                return err
        else:
            return f"{path}[{i}]: tab.floating 元素缺少可驗證之 pane 或 content"
    return None


def validate_herdr_app_document(value) -> str | None:
    """Validate `herdr-app` document against all known serde-decoded fields of
    herdr-app@3b155aa (src/mirror.rs + src/layout.rs + src/layout/option_sets.rs)."""
    if value is None:
        return None
    if not isinstance(value, dict):
        return f"document value 必須為 null 或 JSON 物件，實際為 {type(value).__name__}"
    if "spaces" in value:
        if not isinstance(value["spaces"], list):
            return "document.spaces 必須為陣列（不可為 null）"
        for si, sp in enumerate(value["spaces"]):
            spath = f"spaces[{si}]"
            if not isinstance(sp, dict):
                return f"{spath}: SharedSpace 必須為物件"
            for sk in ("id", "name", "folder"):
                if sk in sp and not isinstance(sp[sk], str):
                    return f"{spath}.{sk}: 必須為字串（不可為 null）"
            if "tabs" in sp:
                if not isinstance(sp["tabs"], list):
                    return f"{spath}.tabs: 必須為陣列（不可為 null）"
                for ti, tab in enumerate(sp["tabs"]):
                    tpath = f"{spath}.tabs[{ti}]"
                    if not isinstance(tab, dict):
                        return f"{tpath}: SharedTab 必須為物件"
                    for tk in ("id", "name"):
                        if tk in tab and not isinstance(tab[tk], str):
                            return f"{tpath}.{tk}: 必須為字串（不可為 null）"
                    if "root" in tab:
                        err = _validate_node(tab["root"], is_root=True, depth=0, path=f"{tpath}.root")
                        if err:
                            return err
                    if "floating" in tab and tab["floating"] is not None:
                        err = _validate_tab_floating(tab["floating"], f"{tpath}.floating")
                        if err:
                            return err
    return None


def build_expected_tabs(live_by_role: dict[str, str]) -> list[dict]:
    """Single deterministic pure layout builder shared by initial creation,
    degraded layouts, strict idempotent matching, drift repair and --reset.
    `live_by_role` maps role -> local terminal address (without machine/ prefix).
    For Tab 1 (opencode/codex) the pane title is set to the pane's HC_TERMINAL_ID
    (i.e. its local terminal address) so the title directly shows the terminal ID."""

    def _blk(role: str, weight: float | None = None) -> dict:
        # Tab 1 的 opencode / codex pane 以 HC_TERMINAL_ID (local address) 作為 pane title
        if role in ("opencode", "codex"):
            title = live_by_role[role]
        else:
            title = ROLE_TITLES[role]
        node = {
            "type": "block",
            "content": {"terminal": live_by_role[role]},
            "title": title,
        }
        if weight is not None:
            node["size"] = {"weight": weight}
        return node

    tabs = []

    # Tab 1: ① agents (opencode 2.0 : codex 1.0)
    has_oc = "opencode" in live_by_role
    has_cx = "codex" in live_by_role
    if has_oc and has_cx:
        tabs.append({
            "name": "① agents",
            "root": {"type": "row", "children": [_blk("opencode", 2.0), _blk("codex", 1.0)]},
        })
    elif has_oc:
        tabs.append({
            "name": "① agents",
            "root": {"type": "row", "children": [_blk("opencode")]},
        })
    elif has_cx:
        tabs.append({
            "name": "① agents",
            "root": {"type": "row", "children": [_blk("codex")]},
        })

    # Tab 2: ② plugins+git (column 2.0:1.0; upper row file-viewer 0.76 : openspec 0.24; lower git 1.0)
    has_fv = "file-viewer" in live_by_role
    has_os = "openspec" in live_by_role
    has_gt = "git" in live_by_role
    if (has_fv or has_os) and has_gt:
        if has_fv and has_os:
            upper = {
                "type": "row",
                "size": {"weight": 2.0},
                "children": [_blk("file-viewer", 0.76), _blk("openspec", 0.24)],
            }
        elif has_fv:
            upper = _blk("file-viewer", 2.0)
        else:
            upper = _blk("openspec", 2.0)
        tabs.append({
            "name": "② plugins+git",
            "root": {"type": "column", "children": [upper, _blk("git", 1.0)]},
        })
    elif has_fv and has_os:
        tabs.append({
            "name": "② plugins+git",
            "root": {"type": "row", "children": [_blk("file-viewer", 0.76), _blk("openspec", 0.24)]},
        })
    elif has_fv:
        tabs.append({
            "name": "② plugins+git",
            "root": {"type": "row", "children": [_blk("file-viewer")]},
        })
    elif has_os:
        tabs.append({
            "name": "② plugins+git",
            "root": {"type": "row", "children": [_blk("openspec")]},
        })
    elif has_gt:
        tabs.append({
            "name": "② plugins+git",
            "root": {"type": "row", "children": [_blk("git")]},
        })

    # Tab 3: ③ shell (single pane in row root, no extra size)
    if "shell" in live_by_role:
        tabs.append({
            "name": "③ shell",
            "root": {"type": "row", "children": [_blk("shell")]},
        })

    return tabs


def _collect_node_terminals(node, out: set[str]) -> None:
    if not isinstance(node, dict):
        return
    if node.get("type") == "block":
        c = node.get("content")
        if isinstance(c, dict) and isinstance(c.get("terminal"), str):
            out.add(c["terminal"])
    for fl in node.get("floating") or []:
        if isinstance(fl, dict):
            c = fl.get("content")
            if isinstance(c, dict) and isinstance(c.get("terminal"), str):
                out.add(c["terminal"])
    for ch in _node_children(node):
        _collect_node_terminals(ch, out)


def collect_space_terminals(space: dict) -> set[str]:
    """Recursively collect all terminal IDs referenced by a space across tiled blocks,
    node-level `floating`, and tab-level `floating`."""
    out: set[str] = set()
    for tab in space.get("tabs") or []:
        if not isinstance(tab, dict):
            continue
        _collect_node_terminals(tab.get("root"), out)
        for fl in tab.get("floating") or []:
            if isinstance(fl, dict):
                if "pane" in fl:
                    _collect_node_terminals(fl["pane"], out)
                c = fl.get("content")
                if isinstance(c, dict) and isinstance(c.get("terminal"), str):
                    out.add(c["terminal"])
    return out


def _collect_node_ids(node, out: set[str]) -> None:
    if not isinstance(node, dict):
        return
    nid = node.get("id")
    if isinstance(nid, str) and nid:
        out.add(nid)
    for fl in node.get("floating") or []:
        if isinstance(fl, dict):
            fid = fl.get("id")
            if isinstance(fid, str) and fid:
                out.add(fid)
    for ch in _node_children(node):
        _collect_node_ids(ch, out)


def collect_space_ids(space: dict) -> set[str]:
    """Recursively collect all non-empty IDs in a space (space.id, tab.id, node.id, floating ids)."""
    out: set[str] = set()
    sid = space.get("id")
    if isinstance(sid, str) and sid:
        out.add(sid)
    for tab in space.get("tabs") or []:
        if not isinstance(tab, dict):
            continue
        tid = tab.get("id")
        if isinstance(tid, str) and tid:
            out.add(tid)
        _collect_node_ids(tab.get("root"), out)
        for fl in tab.get("floating") or []:
            if isinstance(fl, dict):
                fid = fl.get("id")
                if isinstance(fid, str) and fid:
                    out.add(fid)
                if "pane" in fl:
                    _collect_node_ids(fl["pane"], out)
    return out


def _node_has_non_terminal_or_floating(node) -> bool:
    if not isinstance(node, dict):
        return False
    if node.get("floating"):
        return True
    ntype = node.get("type")
    if ntype == "block":
        c = node.get("content")
        if not (isinstance(c, dict) and set(c.keys()) == {"terminal"} and isinstance(c.get("terminal"), str)):
            return True
    elif ntype == "stack":
        hdr = node.get("header")
        if isinstance(hdr, dict) and isinstance(hdr.get("content"), dict) and "mod" in hdr["content"]:
            return True
    for ch in _node_children(node):
        if _node_has_non_terminal_or_floating(ch):
            return True
    return False


def space_has_non_terminal_or_floating(space: dict) -> bool:
    """Return True if space contains any non-terminal content (mod/context/agent)
    or any non-empty node-level or tab-level floating entries."""
    for tab in space.get("tabs") or []:
        if not isinstance(tab, dict):
            continue
        if tab.get("floating"):
            return True
        if _node_has_non_terminal_or_floating(tab.get("root")):
            return True
    return False


def managed_space_owner_cwd(space: dict, path_info: dict | None = None) -> tuple[str | None, str | None]:
    """For a space with managed_by == 'init-workspace', return (resolved_owner_cwd, error).
    Rejects contradictory non-empty workspace_cwd vs folder, unresolvable_error paths, or non-string workspace_cwd."""
    if "workspace_cwd" in space and space["workspace_cwd"] is not None and not isinstance(space["workspace_cwd"], str):
        return None, f"受管 space ({space.get('id')!r}) 的 workspace_cwd 非字串: {space['workspace_cwd']!r}"
    ws = space.get("workspace_cwd") or ""
    fl = space.get("folder") or ""
    if path_info is not None:
        for label, p in (("workspace_cwd", ws), ("folder", fl)):
            if p and p in path_info and path_info[p]["kind"] == "unresolvable_error":
                return None, f"受管 space ({space.get('id')!r}) 的 {label}={p!r} 路徑解析失敗: {path_info[p].get('error', 'unknown')}"
    ws_val = resolved_or_norm(ws, path_info) if ws else ""
    fl_val = resolved_or_norm(fl, path_info) if fl else ""
    if ws and fl:
        ws_kind = path_info[ws]["kind"] if (path_info is not None and ws in path_info) else None
        fl_kind = path_info[fl]["kind"] if (path_info is not None and fl in path_info) else None
        if (ws_kind is not None and fl_kind is not None and ws_kind != fl_kind) or (ws_val != fl_val):
            return (
                None,
                f"受管 space ({space.get('id')!r}) 標記矛盾: workspace_cwd={ws!r} ({ws_val!r}) 與 folder={fl!r} ({fl_val!r}) 不一致",
            )
    owner = ws_val or fl_val
    return owner, None


def analyze_managed_ownership(doc_spaces: list[dict], target_cwd: str, path_info: dict | None = None):
    """Validate all managed spaces (contradiction check) and find the unique target managed space.
    Returns (target_idx, target_space, managed_entries, error_str_or_None).
    managed_entries: list of (idx, space, owner_cwd)."""
    norm_target = resolved_or_norm(target_cwd, path_info) if path_info is not None else norm_cwd(target_cwd)
    managed_entries = []
    target_matches = []
    for idx, sp in enumerate(doc_spaces):
        if sp.get("managed_by") != "init-workspace":
            continue
        owner_cwd, err = managed_space_owner_cwd(sp, path_info=path_info)
        if err is not None:
            return None, None, [], err
        managed_entries.append((idx, sp, owner_cwd))
        if owner_cwd == norm_target:
            target_matches.append((idx, sp))

    if len(target_matches) > 1:
        ids = ", ".join(repr(s.get("id", "")) for _, s in target_matches)
        return None, None, [], f"偵測到多個歸屬目標 cwd ({norm_target}) 的重複受管 space: {ids}"

    if target_matches:
        return target_matches[0][0], target_matches[0][1], managed_entries, None
    return None, None, managed_entries, None


def collect_retained_info(doc_spaces: list[dict], target_idx: int | None, active_delete_ids: set[str] | None = None):
    """Collect reserved IDs, manual-manual duplicate space IDs (warnings only),
    retained space list, and final index where the managed space will reside."""
    del_ids = active_delete_ids or set()
    retained = []
    reserved_ids: set[str] = set()
    seen_retained_space_ids: set[str] = set()
    dup_retained_space_ids: list[str] = []
    before_target = 0

    for idx, sp in enumerate(doc_spaces):
        if idx == target_idx:
            continue
        if sp.get("id") in del_ids:
            continue
        if target_idx is not None and idx < target_idx:
            before_target += 1
        retained.append(sp)
        sid = sp.get("id")
        if isinstance(sid, str) and sid:
            if sid in seen_retained_space_ids and sid not in dup_retained_space_ids:
                dup_retained_space_ids.append(sid)
            seen_retained_space_ids.add(sid)
        reserved_ids.update(collect_space_ids(sp))

    final_managed_idx = before_target if target_idx is not None else len(retained)
    return retained, reserved_ids, dup_retained_space_ids, final_managed_idx


def find_cross_space_terminal_overlaps(retained_spaces: list[dict], live_managed_local_ids: set[str]) -> list[tuple[str, str]]:
    """Return list of (space_id, terminal_local_id) for any retained space referencing a managed live terminal."""
    overlaps = []
    if not live_managed_local_ids:
        return overlaps
    for sp in retained_spaces:
        refs = collect_space_terminals(sp)
        hit = refs & live_managed_local_ids
        if hit:
            sid = sp.get("id") or "<unnamed-space>"
            for tid in sorted(hit):
                overlaps.append((sid, tid))
    return overlaps


def _node_matches_expected(
    actual: dict,
    expected: dict,
    is_root: bool,
    seen_managed_ids: set[str],
    reserved_ids: set[str],
) -> bool:
    if not isinstance(actual, dict):
        return False
    nid = actual.get("id")
    if not isinstance(nid, str) or not nid:
        return False
    if not is_root:
        if nid in reserved_ids or nid in seen_managed_ids:
            return False
        seen_managed_ids.add(nid)

    etype = expected["type"]
    if actual.get("type") != etype:
        return False

    has_exp_size = "size" in expected
    if etype in ("row", "column"):
        req_keys = {"id", "type", "children"}
    elif etype == "block":
        req_keys = {"id", "type", "content", "title"}
    else:
        return False
    if has_exp_size:
        req_keys.add("size")

    actual_keys = set(actual.keys())
    if not req_keys.issubset(actual_keys):
        return False
    extra_keys = actual_keys - req_keys
    for ek in extra_keys:
        if ek == "hidden" and actual["hidden"] is False:
            continue
        if ek == "floating" and isinstance(actual["floating"], list) and len(actual["floating"]) == 0:
            continue
        return False

    if has_exp_size:
        asz = actual["size"]
        if not isinstance(asz, dict) or set(asz.keys()) != {"weight"}:
            return False
        wf = _safe_float(asz["weight"])
        if wf is None or not (abs(wf) <= F32_MAX and wf > 0.0):
            return False
        if abs(wf - float(expected["size"]["weight"])) > WEIGHT_TOLERANCE:
            return False

    if etype == "block":
        ac = actual["content"]
        if not isinstance(ac, dict) or set(ac.keys()) != {"terminal"}:
            return False
        if ac["terminal"] != expected["content"]["terminal"]:
            return False
        if actual["title"] != expected["title"]:
            return False
        return True

    ach = actual["children"]
    ech = expected["children"]
    if not isinstance(ach, list) or len(ach) != len(ech):
        return False
    return all(
        _node_matches_expected(ac_i, ec_i, is_root=False, seen_managed_ids=seen_managed_ids, reserved_ids=reserved_ids)
        for ac_i, ec_i in zip(ach, ech)
    )


def space_matches_expected(
    space: dict,
    space_index: int,
    expected_tabs: list[dict],
    reserved_ids: set[str],
    target_cwd: str,
    total_spaces: int | None = None,
) -> bool:
    """Strict idempotent whitelist check for the managed space."""
    if space_index >= HC_TUI_SPACE_LIMIT:
        return False
    if total_spaces is not None and total_spaces > HC_TUI_SPACE_LIMIT:
        return False
    sid = space.get("id")
    if not isinstance(sid, str) or not SPACE_ID_RE.fullmatch(sid) or sid in reserved_ids:
        return False
    if space.get("name") != "":
        return False
    # Canonical exact equality for both folder and workspace_cwd
    if space.get("folder") != target_cwd:
        return False
    if space.get("workspace_cwd") != target_cwd:
        return False
    if space.get("managed_by") != "init-workspace":
        return False

    actual_tabs = space.get("tabs")
    if not isinstance(actual_tabs, list) or len(actual_tabs) != len(expected_tabs):
        return False

    seen_managed_ids = {sid}
    for atab, etab in zip(actual_tabs, expected_tabs):
        if not isinstance(atab, dict):
            return False
        tid = atab.get("id")
        if not isinstance(tid, str) or not TAB_ID_RE.fullmatch(tid):
            return False
        if tid in reserved_ids or tid in seen_managed_ids:
            return False
        seen_managed_ids.add(tid)
        if atab.get("name") != etab["name"]:
            return False
        if "floating" in atab:
            if not isinstance(atab["floating"], list) or len(atab["floating"]) != 0:
                return False
        aroot = atab.get("root")
        if not isinstance(aroot, dict) or aroot.get("id") != tid:
            return False
        if not _node_matches_expected(aroot, etab["root"], is_root=True, seen_managed_ids=seen_managed_ids, reserved_ids=reserved_ids):
            return False
    return True


def extract_tab_ids_by_role(space: dict, live_by_role_local: dict[str, str]) -> dict[str, str]:
    """Map each role in live_by_role_local to its enclosing tab.id in `space`."""
    local_to_role = {lid: role for role, lid in live_by_role_local.items()}
    out: dict[str, str] = {}
    for tab in space.get("tabs") or []:
        tid = tab.get("id")
        if not isinstance(tid, str):
            continue
        t_terms: set[str] = set()
        _collect_node_terminals(tab.get("root"), t_terms)
        for lid in t_terms:
            role = local_to_role.get(lid)
            if role is not None:
                out[role] = tid
    return out


def _fresh_unique_id(prefix: str, used_ids: set[str]) -> str:
    while True:
        cand = f"{prefix}{secrets.token_hex(16)}"
        if cand not in used_ids:
            used_ids.add(cand)
            return cand


def _materialize_node(exp_node: dict, node_id: str, used_ids: set[str]) -> dict:
    out: dict = {"id": node_id, "type": exp_node["type"]}
    if "size" in exp_node:
        out["size"] = {"weight": float(exp_node["size"]["weight"])}
    if exp_node["type"] == "block":
        out["content"] = {"terminal": exp_node["content"]["terminal"]}
        out["title"] = exp_node["title"]
    else:
        children = []
        for ch in exp_node["children"]:
            cid = _fresh_unique_id("p" if ch["type"] == "block" else "s", used_ids)
            children.append(_materialize_node(ch, cid, used_ids))
        out["children"] = children
    return out


def build_updated_document(
    doc_val,
    target_idx: int | None,
    target_space: dict | None,
    active_delete_ids: set[str],
    expected_tabs: list[dict],
    reserved_ids: set[str],
    target_cwd: str,
    live_by_role_local: dict[str, str],
) -> tuple[dict, str, dict[str, str], dict, bool]:
    """Build updated herdr-app document preserving top-level unknown keys,
    all retained spaces in original order, target SharedSpace unknown keys,
    and same-name SharedTab non-reserved keys (never migrating old node-level unknown keys).
    Returns (new_doc, space_id, tab_ids_by_role, new_managed_space, reallocated_space_id)."""
    base_doc = copy.deepcopy(doc_val) if isinstance(doc_val, dict) else {}
    orig_spaces = base_doc.get("spaces", []) if isinstance(base_doc.get("spaces"), list) else []

    used_ids = set(reserved_ids)
    reallocated_space_id = False
    existing_sid = target_space.get("id") if isinstance(target_space, dict) else None
    if isinstance(existing_sid, str) and SPACE_ID_RE.fullmatch(existing_sid) and existing_sid not in used_ids:
        space_id = existing_sid
        used_ids.add(space_id)
    else:
        if isinstance(target_space, dict):
            reallocated_space_id = True
        space_id = _fresh_unique_id("sp", used_ids)

    # Index existing same-name tabs on target_space for non-reserved key preservation
    # and exclude previous tab/node IDs so reset/repair always issues strictly fresh tab IDs.
    old_tabs_by_name: dict[str, list[dict]] = {}
    if isinstance(target_space, dict):
        for ot in target_space.get("tabs") or []:
            if isinstance(ot, dict):
                otid = ot.get("id")
                if isinstance(otid, str) and otid:
                    used_ids.add(otid)
                if isinstance(ot.get("name"), str):
                    old_tabs_by_name.setdefault(ot["name"], []).append(ot)

    new_tabs = []
    for etab in expected_tabs:
        tab_id = _fresh_unique_id("tb", used_ids)
        root_node = _materialize_node(etab["root"], tab_id, used_ids)
        tab_obj: dict = {}
        matched_old = old_tabs_by_name.get(etab["name"])
        if matched_old:
            ot = matched_old.pop(0)
            for k, v in ot.items():
                if k not in ("id", "name", "root", "floating"):
                    tab_obj[k] = copy.deepcopy(v)
        tab_obj["id"] = tab_id
        tab_obj["name"] = etab["name"]
        tab_obj["root"] = root_node
        new_tabs.append(tab_obj)

    new_space: dict = {}
    if isinstance(target_space, dict):
        for k, v in target_space.items():
            if k not in ("id", "name", "folder", "tabs", "managed_by", "workspace_cwd"):
                new_space[k] = copy.deepcopy(v)
    new_space["id"] = space_id
    new_space["name"] = ""
    new_space["folder"] = target_cwd
    new_space["managed_by"] = "init-workspace"
    new_space["workspace_cwd"] = target_cwd
    new_space["tabs"] = new_tabs

    new_spaces = []
    replaced = False
    for idx, sp in enumerate(orig_spaces):
        if idx == target_idx:
            new_spaces.append(new_space)
            replaced = True
        elif sp.get("id") in active_delete_ids:
            continue
        else:
            new_spaces.append(sp)
    if not replaced:
        new_spaces.append(new_space)

    base_doc["spaces"] = new_spaces
    tab_ids_by_role = extract_tab_ids_by_role(new_space, live_by_role_local)
    return base_doc, space_id, tab_ids_by_role, new_space, reallocated_space_id


def find_orphan_historical_managed_spaces(
    doc_spaces: list[dict],
    target_cwd: str,
    current_live_local_ids: set[str],
    path_info: dict | None = None,
) -> list[tuple[str, str]]:
    """Find managed spaces belonging to other cwds whose referenced terminals are all absent
    from current live terminals."""
    norm_target = resolved_or_norm(target_cwd, path_info) if path_info is not None else norm_cwd(target_cwd)
    orphans = []
    for sp in doc_spaces:
        if sp.get("managed_by") != "init-workspace":
            continue
        owner_cwd, err = managed_space_owner_cwd(sp, path_info=path_info)
        if err is not None or owner_cwd == norm_target:
            continue
        refs = collect_space_terminals(sp)
        if not (refs & current_live_local_ids):
            orphans.append((sp.get("id") or "<no-id>", owner_cwd or "<no-cwd>"))
    return orphans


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
            parsed = json.loads(out, parse_float=_parse_finite_float, parse_constant=_reject_json_constant)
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


def query_target_snapshot(
    call_timeout: float = 3.0,
    enrich_managed: bool = True,
    hard_deadline=None,
    target_names: set[str] | None = None,
):
    """Single `hc ls --all --json` query with strict schema + optional `hc get` enrichment
    (used for kill/rm/run timeout reconciliation)."""
    data, err = hc_json("ls", ["ls", "--all", "--json"], call_timeout=call_timeout, hard_deadline=hard_deadline)
    if err is not None:
        return None, err

    enrich_names = MANAGED_NAMES | (target_names or set())
    target_terms = []
    for t in data["terminals"]:
        if not in_target_scope(t["address"]):
            continue
        t_copy = dict(t)
        if "name" not in t_copy:
            t_copy["name"] = None
        if enrich_managed and t_copy["name"] in enrich_names and "labels" not in t_copy:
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


def anchor_target_cwd(raw_cwd: str) -> tuple[str | None, str | None]:
    """Anchor relative raw_cwd to an absolute path preserving ALL raw segments
    (symlinks, '.', '..', never calling normpath prior to symlink resolution)."""
    if not raw_cwd:
        return None, "目標工作目錄不可為空"
    if raw_cwd.startswith("/"):
        return raw_cwd, None
    if not MACHINE:
        try:
            if CALLER_PWD:
                if not CALLER_PWD.startswith("/"):
                    return None, f"呼叫者工作目錄 ($PWD={CALLER_PWD!r}) 非絕對路徑"
                if not os.path.samefile(CALLER_PWD, "."):
                    return None, f"呼叫者工作目錄 ($PWD={CALLER_PWD!r}) 與實際工作目錄不一致（可能已改指），中止於變更前"
                base_dir = CALLER_PWD
            else:
                base_dir = os.getcwd()
        except OSError as exc:
            return None, f"無法驗證或取得目前工作目錄 ($PWD={CALLER_PWD!r}): {exc}"
    else:
        cmd = [HC_BIN, "exec"] + ON_ARGS + ["--timeout", "5", "--", "python3", "-c", "import os; print(os.getcwd())"]
        rc, out, err = run_with_timeout(cmd, call_timeout=7.0)
        if rc != 0:
            return None, f"遠端基準目錄探測失敗 (exit={rc}" + (f", stderr={err.strip()}" if err.strip() else "") + ")"
        base_dir = out.rstrip("\r\n")
        if not base_dir or not base_dir.startswith("/"):
            return None, f"遠端基準目錄回傳無效絕對路徑: {base_dir!r}"
    if base_dir == "/":
        return "/" + raw_cwd, None
    return base_dir.rstrip("/") + "/" + raw_cwd, None


def resolve_paths_on_core(
    paths: set[str] | list[str],
    baseline_resolved_paths: dict[str, tuple[str, str | None]],
    anchored_target_cwd: str = "",
    canonical_cwd: str = "",
    hard_deadline=None,
) -> tuple[dict | None, str | None]:
    """Resolve candidate paths on the target Core using `os.path.realpath(..., strict=True)`
    and `stat.S_ISDIR`, strictly distinguishing ENOENT vs EACCES/EPERM/ELOOP/ENOTDIR/non-dir.
    Never uses cached values to skip re-resolution; detects any drift against baseline_resolved_paths."""
    unique_paths = sorted(
        {p for p in paths if isinstance(p, str) and p}
        | ({anchored_target_cwd} if anchored_target_cwd else set())
    )
    if not unique_paths:
        return {}, None

    resolver_code = (
        "import json, os, stat\n"
        f"paths = {unique_paths!r}\n"
        "out = {}\n"
        "for p in paths:\n"
        "    if not isinstance(p, str) or not p.startswith('/'):\n"
        "        out[p] = {'kind': 'nonexistent', 'resolved': None, 'error': 'non-absolute'}\n"
        "        continue\n"
        "    try:\n"
        "        rp = os.path.realpath(p, strict=True)\n"
        "        st = os.stat(rp)\n"
        "        if stat.S_ISDIR(st.st_mode):\n"
        "            out[p] = {'kind': 'existing_dir', 'resolved': rp}\n"
        "        else:\n"
        "            out[p] = {'kind': 'unresolvable_error', 'resolved': None, 'error': 'not a directory'}\n"
        "    except FileNotFoundError as exc:\n"
        "        out[p] = {'kind': 'nonexistent', 'resolved': None, 'error': str(exc)}\n"
        "    except OSError as exc:\n"
        "        out[p] = {'kind': 'unresolvable_error', 'resolved': None, 'error': f'{type(exc).__name__}(errno={exc.errno}): {exc}'}\n"
        "print(json.dumps(out))\n"
    )
    cmd = [HC_BIN, "exec"] + ON_ARGS + ["--timeout", "5", "--", "python3", "-c", resolver_code]
    rc, out, err = run_with_timeout(cmd, call_timeout=7.0, hard_deadline=hard_deadline)
    if rc != 0:
        return None, f"目標 Core 路徑批次解析失敗 (exit={rc}" + (f", stderr={err.strip()}" if err.strip() else "") + ")"
    if not out.strip():
        return None, "目標 Core 路徑批次解析無輸出"
    try:
        res = json.loads(out)
    except Exception as exc:
        return None, f"目標 Core 路徑批次解析回傳非合法 JSON: {exc}"
    if not isinstance(res, dict):
        return None, f"目標 Core 路徑批次解析回傳非物件: {res!r}"

    for p in unique_paths:
        info = res.get(p)
        if not isinstance(info, dict) or info.get("kind") not in ("existing_dir", "nonexistent", "unresolvable_error"):
            return None, f"目標 Core 路徑批次解析缺少或格式無效 ({p!r}): {info!r}"
        kind = info["kind"]
        resolved = info.get("resolved")
        if kind == "unresolvable_error":
            return None, f"目標 Core 路徑解析錯誤 ({p!r}): {info.get('error', 'unknown')}"
        if kind == "existing_dir" and (not isinstance(resolved, str) or not resolved.startswith("/")):
            return None, f"目標 Core 路徑解析回傳無效目錄路徑 ({p!r}): {resolved!r}"
        if p == anchored_target_cwd and canonical_cwd:
            if kind != "existing_dir" or resolved != canonical_cwd:
                return (
                    None,
                    f"目標路徑 {anchored_target_cwd!r} 解析結果已漂移 ({kind}:{resolved!r} != {canonical_cwd!r})",
                )
        cur_pair = (kind, resolved)
        if p in baseline_resolved_paths:
            if baseline_resolved_paths[p] != cur_pair:
                return (
                    None,
                    f"偵測到路徑基準改指漂移 ({p!r}: {baseline_resolved_paths[p]!r} -> {cur_pair!r})",
                )
        else:
            baseline_resolved_paths[p] = cur_pair
    return res, None


def collect_doc_candidate_paths(doc_val) -> set[str]:
    out: set[str] = set()
    if not isinstance(doc_val, dict):
        return out
    for sp in doc_val.get("spaces") or []:
        if not isinstance(sp, dict):
            continue
        if sp.get("managed_by") != "init-workspace":
            continue
        for k in ("folder", "workspace_cwd"):
            v = sp.get(k)
            if isinstance(v, str) and v:
                out.add(v)
    return out


def query_target_snapshot_merged(
    canonical_cwd: str,
    target_names: set[str],
    anchored_target_cwd: str,
    baseline_resolved_paths: dict[str, tuple[str, str | None]],
    extra_paths: set[str] | None = None,
    fetch_doc_fn=None,
    call_timeout: float = 3.0,
    hard_deadline=None,
):
    """Bounded dual-query snapshot merge:
    1. ls1 = hc ls --all --json
    2. ls2 = hc ls --all --label managed_by=init-workspace --json
    3. optional fetch_doc_fn() -> doc_val, doc_ver (in exact preflight/CAS order)
    4. verify hidden_finished == 0, ls2 - ls1 == empty, ls1 - ls2 managed == empty, intersection match
    5. single-round batch resolve_paths_on_core (with baseline_resolved_paths drift detection)
    6. hc get enrichment & contradiction check (at most 1 bounded retry on ls/get inconsistency).
    Returns (snap, path_info, doc_result, error_str_or_None)."""
    enrich_names = target_names | MANAGED_NAMES
    last_inconsistency = None

    for merge_attempt in (1, 2):
        if hard_deadline is not None and time.monotonic() >= hard_deadline:
            return None, None, None, "已達截止時間，未發起 hc ls 雙查詢"

        ls1, err1 = hc_json("ls", ["ls", "--all", "--json"], call_timeout=call_timeout, hard_deadline=hard_deadline)
        if err1 is not None:
            return None, None, None, f"hc ls --all --json 失敗: {err1}"

        ls2, err2 = hc_json(
            "ls",
            ["ls", "--all", "--label", "managed_by=init-workspace", "--json"],
            call_timeout=call_timeout,
            hard_deadline=hard_deadline,
        )
        if err2 is not None:
            return None, None, None, f"hc ls --all --label managed_by=init-workspace --json 失敗: {err2}"

        doc_result = None
        if fetch_doc_fn is not None:
            try:
                doc_result = fetch_doc_fn()
            except HcRpcError as exc:
                return None, None, None, f"RPC_ERROR:{exc.kind}:{exc.message}"

        if ls1["hidden_finished"] != 0:
            return None, None, doc_result, f"hc ls --all 回報 hidden_finished={ls1['hidden_finished']} > 0"
        if ls2["hidden_finished"] != 0:
            return None, None, doc_result, f"hc ls --label 回報 hidden_finished={ls2['hidden_finished']} > 0"

        by_addr1 = {t["address"]: t for t in ls1["terminals"] if in_target_scope(t["address"])}
        by_addr2 = {t["address"]: t for t in ls2["terminals"] if in_target_scope(t["address"])}

        inconsistency_reason = None
        diff_2_1 = sorted(set(by_addr2) - set(by_addr1))
        if diff_2_1:
            inconsistency_reason = f"ls2 - ls1 非空 ({', '.join(diff_2_1)})"

        if not inconsistency_reason:
            diff_1_2_managed = sorted(
                a for a in (set(by_addr1) - set(by_addr2))
                if (by_addr1[a].get("labels") or {}).get("managed_by") == "init-workspace"
            )
            if diff_1_2_managed:
                inconsistency_reason = f"ls1 - ls2 中仍帶 managed_by=init-workspace ({', '.join(diff_1_2_managed)})"

        if not inconsistency_reason:
            for addr in sorted(set(by_addr1) & set(by_addr2)):
                t1, t2 = by_addr1[addr], by_addr2[addr]
                if t1["state"] != t2["state"] or t1.get("name") != t2.get("name") or t1["cwd"] != t2["cwd"]:
                    inconsistency_reason = f"ls1/ls2 交集屬性不一致 ({addr})"
                    break
                if "labels" in t2 and t2["labels"].get("managed_by") != "init-workspace":
                    inconsistency_reason = f"ls2 回傳記錄缺少 managed_by=init-workspace ({addr})"
                    break
                if "labels" in t1 and "labels" in t2 and t1["labels"] != t2["labels"]:
                    inconsistency_reason = f"ls1/ls2 交集 labels 不一致 ({addr})"
                    break

        if inconsistency_reason:
            last_inconsistency = inconsistency_reason
            if merge_attempt == 1:
                log(f"警告: 雙查詢快照不一致 ({inconsistency_reason})，執行有界重查 (1/1)...")
                continue
            return None, None, doc_result, f"雙查詢快照重查後仍不一致: {inconsistency_reason}"

        cand_paths: set[str] = set()
        if anchored_target_cwd:
            cand_paths.add(anchored_target_cwd)
        for t in list(by_addr1.values()) + list(by_addr2.values()):
            if t["cwd"]:
                cand_paths.add(t["cwd"])
            if "labels" in t:
                ws = t["labels"].get("workspace_cwd", "")
                if ws:
                    cand_paths.add(ws)
        if doc_result is not None:
            cand_paths |= collect_doc_candidate_paths(doc_result[0])
        if extra_paths:
            cand_paths |= set(extra_paths)

        path_info, path_err = resolve_paths_on_core(
            cand_paths,
            baseline_resolved_paths,
            anchored_target_cwd=anchored_target_cwd,
            canonical_cwd=canonical_cwd,
            hard_deadline=hard_deadline,
        )
        if path_err is not None:
            return None, None, doc_result, path_err

        merged_terms = []
        get_inconsistency = None
        for addr in sorted(by_addr1):
            t1 = by_addr1[addr]
            t_copy = dict(t1)
            if "name" not in t_copy:
                t_copy["name"] = None

            in_ls2 = addr in by_addr2
            ls1_managed = (t1.get("labels") or {}).get("managed_by") == "init-workspace"
            name_match = t_copy["name"] in enrich_names
            cwd_info = path_info.get(t1["cwd"]) if t1["cwd"] else None
            cwd_match = bool(
                canonical_cwd
                and cwd_info is not None
                and cwd_info["kind"] == "existing_dir"
                and cwd_info["resolved"] == canonical_cwd
            )

            if in_ls2 or ls1_managed or name_match or cwd_match:
                full_t, get_err = hc_json(
                    "get",
                    ["get", addr, "--json"],
                    call_timeout=call_timeout,
                    hard_deadline=hard_deadline,
                    expected_address=addr,
                )
                if get_err is not None:
                    return None, None, doc_result, f"hc get {addr} 失敗: {get_err}"

                if (
                    full_t["state"] != t1["state"]
                    or full_t["name"] != t1.get("name")
                    or full_t["cwd"] != t1["cwd"]
                ):
                    get_inconsistency = f"hc get ({addr}) 與 hc ls 屬性矛盾"
                    break

                get_labels = full_t["labels"]
                get_managed = get_labels.get("managed_by") == "init-workspace"
                if in_ls2 and not get_managed:
                    get_inconsistency = f"hc get ({addr}) 顯示已無 managed_by=init-workspace（與 ls2 矛盾）"
                    break
                if (not in_ls2) and get_managed:
                    get_inconsistency = f"hc get ({addr}) 顯示具 managed_by=init-workspace（但不在 ls2）"
                    break

                for src_lbls in (
                    ([t1["labels"]] if "labels" in t1 else [])
                    + ([by_addr2[addr]["labels"]] if (in_ls2 and "labels" in by_addr2[addr]) else [])
                ):
                    if src_lbls != get_labels:
                        get_inconsistency = f"hc get ({addr}) labels 與 hc ls 不一致 ({src_lbls!r} != {get_labels!r})"
                        break
                if get_inconsistency:
                    break

                ws_cwd = get_labels.get("workspace_cwd", "")
                if ws_cwd and ws_cwd not in path_info:
                    new_pinfo, new_perr = resolve_paths_on_core(
                        {ws_cwd},
                        baseline_resolved_paths,
                        anchored_target_cwd=anchored_target_cwd,
                        canonical_cwd=canonical_cwd,
                        hard_deadline=hard_deadline,
                    )
                    if new_perr is not None:
                        return None, None, doc_result, new_perr
                    path_info.update(new_pinfo)

                t_copy["name"] = full_t["name"]
                t_copy["cwd"] = full_t["cwd"]
                t_copy["state"] = full_t["state"]
                t_copy["labels"] = get_labels
            elif "labels" not in t_copy:
                t_copy["labels"] = {}

            merged_terms.append(t_copy)

        if get_inconsistency:
            last_inconsistency = get_inconsistency
            if merge_attempt == 1:
                log(f"警告: 補查對帳不一致 ({get_inconsistency})，執行有界重查 (1/1)...")
                continue
            return None, None, doc_result, f"補查對帳重查後仍不一致: {get_inconsistency}"

        return {
            "hidden_finished": ls1["hidden_finished"],
            "machines": ls1.get("machines", []),
            "terminals": merged_terms,
        }, path_info, doc_result, None

    return None, None, None, f"雙查詢快照不一致: {last_inconsistency or 'unknown'}"


def probe_core_tools(anchored_target_cwd: str):
    """Probe target CWD (strict realpath + S_ISDIR) and normalize candidate tools
    to verified executable absolute paths inside the target Core's actual PATH and CWD."""
    probe_code = (
        "import json, os, shutil, stat\n"
        f"cands = {PROBE_CANDIDATES!r}\n"
        "cwd = os.getcwd()\n"
        "canon = None; cwd_ok = False; cwd_err = None\n"
        "try:\n"
        "    rp = os.path.realpath(cwd, strict=True)\n"
        "    st = os.stat(rp)\n"
        "    if stat.S_ISDIR(st.st_mode):\n"
        "        canon = rp; cwd_ok = True\n"
        "    else:\n"
        "        cwd_err = 'not a directory'\n"
        "except FileNotFoundError as exc:\n"
        "    cwd_err = f'ENOENT: {exc}'\n"
        "except OSError as exc:\n"
        "    cwd_err = f'{type(exc).__name__}(errno={exc.errno}): {exc}'\n"
        "tools = {}\n"
        "for n in cands:\n"
        "    p = shutil.which(n)\n"
        "    if p:\n"
        "        ap = os.path.abspath(p)\n"
        "        tools[n] = ap if (os.path.isfile(ap) and os.access(ap, os.X_OK)) else None\n"
        "    else:\n"
        "        tools[n] = None\n"
        "print(json.dumps({'cwd_ok': cwd_ok, 'cwd': cwd, 'canonical_cwd': canon, 'cwd_err': cwd_err, 'tools': tools}))\n"
    )
    cmd = [HC_BIN, "exec"] + ON_ARGS + ["--cwd", anchored_target_cwd, "--timeout", "5", "--", "python3", "-c", probe_code]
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
    if data["cwd_ok"]:
        cc = data.get("canonical_cwd")
        if not isinstance(cc, str) or not cc.startswith("/"):
            return None, f"hc exec 工具探測回傳無效 canonical_cwd: {cc!r}"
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


def classify_terminal_record(
    term: dict,
    canonical_cwd: str,
    target_names_by_role: dict[str, str],
    target_names: set[str],
    path_info: dict,
) -> tuple[str, str | None, str | None]:
    """Classify a single terminal record strictly using target-Core resolved paths.
    Returns (category, role_or_None, error_detail_or_None).
    Categories:
      - 'fatal': fail-closed error in ALL modes (including --reset --force)
      - 'same_cwd_qualified': valid managed same-cwd terminal (new <role>-<hash16> or legacy bare <role>)
      - 'same_cwd_corrupted': identifiable same-cwd corrupted managed record (requires --reset --force)
      - 'other_cwd': healthy managed terminal belonging to another valid cwd (never touched)
      - 'unmanaged_conflict': unmanaged terminal occupying one of target_names
      - 'unrelated': unmanaged terminal not occupying target_names
    """
    addr = term["address"]
    tname = term.get("name")
    labels = term.get("labels") or {}
    cwd = term.get("cwd") or ""

    if labels.get("managed_by") != "init-workspace":
        if tname in target_names:
            for r, tn in target_names_by_role.items():
                if tn == tname:
                    return "unmanaged_conflict", r, None
        return "unrelated", None, None

    ws_cwd = labels.get("workspace_cwd", "")
    cwd_info = path_info.get(cwd) if cwd else None
    ws_info = path_info.get(ws_cwd) if ws_cwd else None

    if cwd and (cwd_info is None or cwd_info["kind"] == "unresolvable_error"):
        return "fatal", None, f"受管 terminal {tname or '-'} ({addr}) cwd={cwd!r} 無法安全解析"
    if ws_cwd and (ws_info is None or ws_info["kind"] == "unresolvable_error"):
        return "fatal", None, f"受管 terminal {tname or '-'} ({addr}) workspace_cwd={ws_cwd!r} 無法安全解析"

    # Two-value physical directory contradiction rule (ALWAYS fail-closed, even with --reset --force)
    if (
        cwd
        and ws_cwd
        and cwd_info is not None
        and ws_info is not None
        and cwd_info["kind"] == "existing_dir"
        and ws_info["kind"] == "existing_dir"
        and cwd_info["resolved"] != ws_info["resolved"]
    ):
        return (
            "fatal",
            None,
            f"受管 terminal {tname or '-'} ({addr}) 實體目錄矛盾: cwd={cwd!r} ({cwd_info['resolved']!r}) != workspace_cwd={ws_cwd!r} ({ws_info['resolved']!r})",
        )

    def _validate_role_evidence() -> tuple[str | None, bool, str | None]:
        """Returns (role, role_key_present_and_valid, err_msg)."""
        name_role = parse_role_from_name(tname)
        if "role" in labels:
            rval = labels["role"]
            if rval not in MANAGED_ROLES:
                return None, False, f"受管 terminal {tname or '-'} ({addr}) 攜帶無效 role label ({rval!r})"
            if name_role is not None and name_role != rval:
                return None, False, f"受管 terminal {tname or '-'} ({addr}) role label ({rval!r}) 與名稱所指角色 ({name_role!r}) 矛盾"
            return rval, True, None
        if name_role is None:
            return None, False, f"受管 terminal {tname or '-'} ({addr}) 缺少 role label 且名稱無法唯一辨識為 6 角色之一"
        return name_role, False, None

    if ws_cwd:
        if ws_info["kind"] != "existing_dir":
            return (
                "fatal",
                None,
                f"受管 terminal {tname or '-'} ({addr}) workspace_cwd={ws_cwd!r} 不存在，無法確證歸屬",
            )
        ws_resolved = ws_info["resolved"]
        if ws_resolved != canonical_cwd:
            if tname in target_names:
                return (
                    "fatal",
                    None,
                    f"受管 terminal {tname} ({addr}) 屬於其他有效工作區 ({ws_resolved}) 卻與目標名稱撞名（hash 碰撞保護，拒絕清除）",
                )
            return "other_cwd", None, None

        # ws_resolved == canonical_cwd
        if not cwd or cwd_info is None or cwd_info["kind"] != "existing_dir":
            return (
                "fatal",
                None,
                f"受管 terminal {tname or '-'} ({addr}) cwd={cwd!r} 不存在或未確證為 {canonical_cwd!r}",
            )
        # Note: cwd_info['resolved'] == ws_resolved == canonical_cwd guaranteed by contradiction check above
        role, role_key_ok, rerr = _validate_role_evidence()
        if rerr is not None:
            return "fatal", None, rerr
        if role_key_ok and tname in (target_names_by_role[role], role):
            return "same_cwd_qualified", role, None
        return "same_cwd_corrupted", role, None

    # Missing or empty workspace_cwd
    if not cwd or cwd_info is None or cwd_info["kind"] != "existing_dir" or cwd_info["resolved"] != canonical_cwd:
        return (
            "fatal",
            None,
            f"受管 terminal {tname or '-'} ({addr}) 缺少有效 workspace_cwd 且 cwd={cwd!r} 無法確證歸屬目標 {canonical_cwd!r}",
        )

    role, _role_key_ok, rerr = _validate_role_evidence()
    if rerr is not None:
        return "fatal", None, rerr
    return "same_cwd_corrupted", role, None


def is_managed_same_cwd(term: dict, canonical_cwd: str, path_info: dict) -> bool:
    labels = term.get("labels") or {}
    if labels.get("managed_by") != "init-workspace":
        return False
    cwd = term.get("cwd") or ""
    ws_cwd = labels.get("workspace_cwd") or ""
    if not cwd or not ws_cwd:
        return False
    ci = path_info.get(cwd)
    wi = path_info.get(ws_cwd)
    if ci is None or wi is None or ci["kind"] != "existing_dir" or wi["kind"] != "existing_dir":
        return False
    return ci["resolved"] == canonical_cwd and wi["resolved"] == canonical_cwd


def resolve_spec_bin(spec: dict, probed_tools: dict):
    if spec["role"] == "shell":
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


def _format_rpc_error_hint(exc: HcRpcError) -> str:
    if exc.kind == "needs_update":
        return "；請升級目標 herdr-core (hc)"
    if exc.kind == "needs_login":
        return f"；請先執行 `hc machine login {MACHINE}`" if MACHINE else "；請先登入目標機器"
    if exc.kind == "machine_unknown":
        return "；請檢查 `hc machine ls`"
    if exc.kind in ("unavailable", "timeout", "eof"):
        return "；請檢查 `hc server status`"
    return ""


def preflight_validate_terminals_and_doc(
    snap: dict,
    doc_val,
    doc_ver: int,
    path_info: dict,
    canonical_cwd: str,
    target_names_by_role: dict[str, str],
    target_names: set[str],
    tool_available: dict[str, bool],
):
    """Whole-set terminal + herdr-app document preflight (ZERO mutations).
    Returns (clear_queue, kept_live_roles, doc_preflight, error_list_or_None)."""
    fatal_errors: list[str] = []
    unauthorized_conflicts: list[str] = []
    irreplaceable_conflicts: list[str] = []
    clear_queue: list[dict] = []
    kept_live_roles: dict[str, dict] = {}

    by_role_qualified_live: dict[str, list[dict]] = {s["role"]: [] for s in MANAGED_SPECS}
    by_role_qualified_finished: dict[str, list[dict]] = {s["role"]: [] for s in MANAGED_SPECS}
    corrupted_items: list[tuple[dict, str]] = []
    unmanaged_items: list[tuple[dict, str]] = []

    for t in snap["terminals"]:
        cat, role, ferr = classify_terminal_record(
            t, canonical_cwd, target_names_by_role, target_names, path_info
        )
        if cat == "fatal":
            fatal_errors.append(ferr or f"無法處理之 terminal 狀態: {t.get('name') or '-'} ({t['address']})")
        elif cat == "other_cwd" or cat == "unrelated":
            continue
        elif cat == "same_cwd_qualified":
            if t["state"] == "live":
                by_role_qualified_live[role].append(t)
            else:
                by_role_qualified_finished[role].append(t)
        elif cat == "same_cwd_corrupted":
            corrupted_items.append((t, role))
        elif cat == "unmanaged_conflict":
            unmanaged_items.append((t, role))

    # Duplicate same-cwd same-role live records (e.g., both bare name and <role>-<hash16>)
    dup_live_roles: set[str] = set()
    for role, live_list in by_role_qualified_live.items():
        if len(live_list) > 1:
            dup_live_roles.add(role)
            if not (RESET and FORCE):
                addrs = ", ".join(f"{x.get('name')}({x['address']})" for x in live_list)
                unauthorized_conflicts.append(f"同 cwd 角色 {role} 存在重複 live 記錄: {addrs}")
            else:
                for t in live_list:
                    desc = f"{t.get('name') or '-'} ({t['address']}, state=live, 同 cwd 重複 role={role})"
                    if is_protected_caller(t):
                        irreplaceable_conflicts.append(f"{desc} — 為受保護之呼叫者 terminal，無法替換")
                    elif not tool_available[role]:
                        irreplaceable_conflicts.append(f"{desc} — 目標 Core 缺少 {role} 所需工具，無法替換")
                    else:
                        clear_queue.append({
                            "address": t["address"],
                            "name": t.get("name") or "",
                            "role": role,
                            "state": t["state"],
                            "cwd": t["cwd"],
                            "workspace_cwd": (t.get("labels") or {}).get("workspace_cwd", ""),
                            "labels": t.get("labels") or {},
                            "category": "same_cwd_qualified",
                            "is_strict_clear": True,
                        })

    # Identifiable same-cwd corrupted records
    for t, role in corrupted_items:
        labels = t.get("labels") or {}
        desc = f"{t.get('name') or '-'} ({t['address']}, state={t['state']}, 同 cwd 損毀受管記錄 role={role}, cwd={t['cwd']})"
        if not (RESET and FORCE):
            unauthorized_conflicts.append(desc)
        else:
            if is_protected_caller(t):
                irreplaceable_conflicts.append(f"{desc} — 為受保護之呼叫者 terminal，無法替換")
            elif not tool_available[role]:
                irreplaceable_conflicts.append(f"{desc} — 目標 Core 缺少 {role} 所需工具，無法替換")
            else:
                clear_queue.append({
                    "address": t["address"],
                    "name": t.get("name") or "",
                    "role": role,
                    "state": t["state"],
                    "cwd": t["cwd"],
                    "workspace_cwd": labels.get("workspace_cwd", ""),
                    "labels": labels,
                    "category": "same_cwd_corrupted",
                    "is_strict_clear": True,
                })

    # Unmanaged conflicts directly occupying target_names
    for t, role in unmanaged_items:
        labels = t.get("labels") or {}
        desc = f"{t.get('name') or '-'} ({t['address']}, state={t['state']}, 非受管佔用目標名稱 managed_by={labels.get('managed_by')!r})"
        if not (RESET and FORCE):
            unauthorized_conflicts.append(desc)
        else:
            if is_protected_caller(t):
                irreplaceable_conflicts.append(f"{desc} — 為受保護之呼叫者 terminal，無法替換")
            elif not tool_available[role]:
                irreplaceable_conflicts.append(f"{desc} — 目標 Core 缺少 {role} 所需工具，無法替換")
            else:
                clear_queue.append({
                    "address": t["address"],
                    "name": t.get("name") or "",
                    "role": role,
                    "state": t["state"],
                    "cwd": t["cwd"],
                    "workspace_cwd": labels.get("workspace_cwd", ""),
                    "labels": labels,
                    "category": "unmanaged_conflict",
                    "is_strict_clear": True,
                })

    # Qualified same-cwd records (single live + any finished)
    for spec in MANAGED_SPECS:
        role = spec["role"]
        if role not in dup_live_roles:
            for t in by_role_qualified_live[role]:
                protected = is_protected_caller(t)
                if RESET:
                    if protected:
                        log(f"警告: 略過受保護之呼叫者 terminal: {t.get('name')} ({t['address']})")
                        kept_live_roles[role] = t
                    elif tool_available[role]:
                        clear_queue.append({
                            "address": t["address"],
                            "name": t.get("name") or "",
                            "role": role,
                            "state": "live",
                            "cwd": t["cwd"],
                            "workspace_cwd": (t.get("labels") or {}).get("workspace_cwd", ""),
                            "labels": t.get("labels") or {},
                            "category": "same_cwd_qualified",
                            "is_strict_clear": False,
                        })
                    else:
                        log(f"警告: {role} 工具缺失，--reset 保留既有同 cwd live terminal ({t['address']})")
                        kept_live_roles[role] = t
                else:
                    kept_live_roles[role] = t

        for t in by_role_qualified_finished[role]:
            clear_queue.append({
                "address": t["address"],
                "name": t.get("name") or "",
                "role": role,
                "state": "finished",
                "cwd": t["cwd"],
                "workspace_cwd": (t.get("labels") or {}).get("workspace_cwd", ""),
                "labels": t.get("labels") or {},
                "category": "same_cwd_qualified",
                "is_strict_clear": False,
            })

    if fatal_errors:
        return None, None, None, ["錯誤: 預檢偵測到不可恢復或無法確證歸屬之異常記錄（未執行任何變更）:"] + [
            f"  - {e}" for e in fatal_errors
        ]

    if unauthorized_conflicts:
        return None, None, None, ["錯誤: 預檢偵測到未授權衝突或損毀記錄（未執行任何變更；如確認覆蓋目標名稱衝突或可辨識損毀記錄請使用 --reset --force）:"] + [
            f"  - {c}" for c in unauthorized_conflicts
        ]

    if irreplaceable_conflicts:
        return None, None, None, ["錯誤: 預檢偵測到無法替換之衝突（未執行任何變更，避免產生混合或殘缺工作區）:"] + [
            f"  - {c}" for c in irreplaceable_conflicts
        ]

    # Document validation & ownership preflight
    doc_err = validate_herdr_app_document(doc_val)
    if doc_err is not None:
        return None, None, None, [f"錯誤: herdr-app 文件不符合 herdr-app@3b155aa 已知解碼欄位型別: {doc_err}（未執行任何變更）"]

    doc_spaces = doc_val.get("spaces", []) if isinstance(doc_val, dict) else []
    target_idx, target_space, _managed_entries, own_err = analyze_managed_ownership(
        doc_spaces, canonical_cwd, path_info=path_info
    )
    if own_err is not None:
        return None, None, None, [f"錯誤: {own_err}（未執行任何變更）"]

    if target_space is not None and space_has_non_terminal_or_floating(target_space):
        if not (RESET and FORCE):
            return None, None, None, [
                f"錯誤: 既有同 cwd 受管 space ({target_space.get('id')!r}) 含非 terminal mod 或 floating 內容，未帶 --reset --force 拒絕覆寫（未執行任何變更）"
            ]
        log(
            f"警告: 同 cwd 受管 space ({target_space.get('id')!r}) 含非 terminal mod 或 floating 內容，"
            "因指定 --reset --force 將於階段三重建為標準受管 tabs"
        )

    retained_spaces, _reserved_ids, dup_retained_space_ids, final_managed_idx = collect_retained_info(
        doc_spaces, target_idx
    )
    if dup_retained_space_ids:
        log(
            "警告: herdr-app 文件中非受管 space 之間存在重複 space.id "
            f"({', '.join(repr(x) for x in dup_retained_space_ids)})；腳本不修改非受管空間且不阻擋受管流程"
        )

    final_total_spaces = len(retained_spaces) + 1
    if final_managed_idx >= HC_TUI_SPACE_LIMIT or final_total_spaces > HC_TUI_SPACE_LIMIT:
        return None, None, None, [
            f"錯誤: 受管 space 最終索引={final_managed_idx}／總空間數={final_total_spaces}，"
            f"超出 hc-tui@2004b71 前 {HC_TUI_SPACE_LIMIT} 個 space 可見與容量上限（絕不重排使用者既有 spaces）（未執行任何變更）"
        ]

    kept_live_local_ids = {local_terminal_id(t["address"]) for t in kept_live_roles.values()}
    clear_local_ids = {local_terminal_id(item["address"]) for item in clear_queue}
    protected_local_ids = kept_live_local_ids | clear_local_ids
    overlaps = find_cross_space_terminal_overlaps(retained_spaces, protected_local_ids)
    if overlaps:
        desc = ", ".join(f"space={sid!r} terminal={tid!r}" for sid, tid in overlaps)
        return None, None, None, [
            f"錯誤: 偵測到其他保留 space 已引用將保留或待清理之 terminal ({desc})，拒絕接管或清除並中止（未執行任何變更）"
        ]

    pre_reset_tab_ids = set()
    if RESET and target_space is not None:
        for tab in target_space.get("tabs") or []:
            if isinstance(tab, dict) and isinstance(tab.get("id"), str) and tab["id"]:
                pre_reset_tab_ids.add(tab["id"])

    return clear_queue, kept_live_roles, {
        "preflight_version": doc_ver,
        "pre_reset_tab_ids": pre_reset_tab_ids,
    }, None


def verify_before_clear_item(
    item: dict,
    remaining_clear_items: list[dict],
    anchored_target_cwd: str,
    canonical_cwd: str,
    target_names_by_role: dict[str, str],
    target_names: set[str],
    baseline_resolved_paths: dict[str, tuple[str, str | None]],
) -> str | None:
    """Before clearing item N in Stage 1:
    1. Re-read doc.get('herdr-app')
    2. Re-query hc get <address> --json
    3. Re-resolve anchored_target_cwd, doc candidate paths, and item's cwd/workspace_cwd on target Core
       (checking baseline_resolved_paths for any drift)
    4. Verify item qualification/attributes/labels unchanged and no retained space references item or any remaining clear_queue item."""
    addr = item["address"]
    try:
        with HcRpcClient(default_timeout=5.0) as rpc:
            doc_val, _doc_ver = rpc.doc_get("herdr-app", on=MACHINE or None, call_timeout=5.0)
    except HcRpcError as exc:
        return f"清除 {addr} 前重讀 herdr-app 失敗 (kind={exc.kind}): {exc.message}"

    doc_err = validate_herdr_app_document(doc_val)
    if doc_err is not None:
        return f"清除 {addr} 前發現 herdr-app 文件格式異常: {doc_err}"

    fresh_get, get_err = hc_json(
        "get",
        ["get", addr, "--json"],
        call_timeout=3.0,
        expected_address=addr,
    )
    if get_err is not None:
        return f"清除 {addr} 前重查 hc get 失敗（terminal 可能已異動或消失）: {get_err}"

    cand_paths = {anchored_target_cwd} | collect_doc_candidate_paths(doc_val)
    for p in (
        item.get("cwd", ""),
        item.get("workspace_cwd", ""),
        fresh_get.get("cwd", ""),
        (fresh_get.get("labels") or {}).get("workspace_cwd", ""),
    ):
        if p:
            cand_paths.add(p)

    round_pinfo, perr = resolve_paths_on_core(
        cand_paths,
        baseline_resolved_paths,
        anchored_target_cwd=anchored_target_cwd,
        canonical_cwd=canonical_cwd,
    )
    if perr is not None:
        return f"清除 {addr} 前路徑檢查失敗: {perr}"

    # Verify terminal attributes & qualification haven't drifted
    if (
        fresh_get["state"] != item["state"]
        or fresh_get["name"] != (item["name"] or None)
        or fresh_get["cwd"] != item["cwd"]
    ):
        return (
            f"清除 {addr} 前偵測到 terminal 屬性變更 "
            f"(state {item['state']}->{fresh_get['state']}, name {item['name']!r}->{fresh_get['name']!r}, cwd {item['cwd']!r}->{fresh_get['cwd']!r})"
        )
    fresh_lbls = fresh_get["labels"]
    old_lbls = item["labels"]
    if fresh_lbls != old_lbls:
        return f"清除 {addr} 前偵測到 labels 變更 ({old_lbls!r} -> {fresh_lbls!r})"

    fresh_cat, fresh_role, fresh_ferr = classify_terminal_record(
        fresh_get, canonical_cwd, target_names_by_role, target_names, round_pinfo
    )
    if fresh_cat != item["category"] or fresh_role != item["role"] or fresh_ferr is not None:
        return f"清除 {addr} 前偵測到分類資格變更 ({item['category']}/{item['role']} -> {fresh_cat}/{fresh_role}, err={fresh_ferr})"

    doc_spaces = doc_val.get("spaces", []) if isinstance(doc_val, dict) else []
    target_idx, _target_space, _managed_entries, own_err = analyze_managed_ownership(
        doc_spaces, canonical_cwd, path_info=round_pinfo
    )
    if own_err is not None:
        return f"清除 {addr} 前文件所有權檢查失敗: {own_err}"

    retained_spaces, _reserved_ids, _dups, _idx = collect_retained_info(doc_spaces, target_idx)
    check_local_ids = {local_terminal_id(r["address"]) for r in remaining_clear_items}
    overlaps = find_cross_space_terminal_overlaps(retained_spaces, check_local_ids)
    if overlaps:
        desc = ", ".join(f"space={sid!r} terminal={tid!r}" for sid, tid in overlaps)
        return f"清除 {addr} 前偵測到保留 space 新增對待清理 terminal 之引用 ({desc})"

    return None


def _query_stage3_snapshot(
    stage3_deadline: float,
    expected_live_addrs_by_role: dict[str, str],
    anchored_target_cwd: str,
    canonical_cwd: str,
    target_names_by_role: dict[str, str],
    target_names: set[str],
    baseline_resolved_paths: dict[str, tuple[str, str | None]],
    fetch_doc_fn=None,
    extra_paths: set[str] | None = None,
):
    """Re-read target snapshot via dual-query merge + target-Core path resolution under stage3_deadline
    and strictly verify managed terminal set invariants."""
    if time.monotonic() >= stage3_deadline:
        return None, None, None, None, None, "階段三總期限已耗盡，未發起 hc ls"
    snap, path_info, doc_result, err = query_target_snapshot_merged(
        canonical_cwd=canonical_cwd,
        target_names=target_names,
        anchored_target_cwd=anchored_target_cwd,
        baseline_resolved_paths=baseline_resolved_paths,
        extra_paths=extra_paths,
        fetch_doc_fn=fetch_doc_fn,
        call_timeout=5.0,
        hard_deadline=stage3_deadline,
    )
    if err is not None:
        return None, None, None, None, doc_result, err

    terms_by_addr: dict[str, dict] = {}
    all_live_local_ids: set[str] = set()
    observed_managed_live: dict[str, str] = {}

    for t in snap["terminals"]:
        addr = t["address"]
        terms_by_addr[addr] = t
        if t["state"] == "live":
            all_live_local_ids.add(local_terminal_id(addr))

        cat, role, ferr = classify_terminal_record(
            t, canonical_cwd, target_names_by_role, target_names, path_info
        )
        if cat == "fatal":
            return None, None, None, None, doc_result, ferr or f"受管 terminal 異常: {addr}"
        if cat in ("other_cwd", "unrelated"):
            continue
        if cat in ("same_cwd_corrupted", "unmanaged_conflict"):
            return (
                None,
                None,
                None,
                None,
                doc_result,
                f"偵測到異常或非受管衝突項目 ({cat}): {t.get('name') or '-'} ({addr}, state={t['state']}, cwd={t['cwd']})",
            )
        # same_cwd_qualified
        if t["state"] == "finished":
            return (
                None,
                None,
                None,
                None,
                doc_result,
                f"受管 terminal 已結束: {t.get('name')} ({addr})",
            )
        if role in observed_managed_live:
            return (
                None,
                None,
                None,
                None,
                doc_result,
                f"偵測到重複之同 cwd 受管 live terminal: role={role} ({addr})",
            )
        observed_managed_live[role] = addr

    if observed_managed_live != expected_live_addrs_by_role:
        return (
            None,
            None,
            None,
            None,
            doc_result,
            f"受管 live terminal 集合已異動 (expected={expected_live_addrs_by_role}, observed={observed_managed_live})",
        )

    return snap, terms_by_addr, all_live_local_ids, path_info, doc_result, None


def sync_herdr_app_layout(
    doc_preflight: dict,
    expected_live_addrs_by_role: dict[str, str],
    anchored_target_cwd: str,
    canonical_cwd: str,
    target_names_by_role: dict[str, str],
    target_names: set[str],
    baseline_resolved_paths: dict[str, tuple[str, str | None]],
) -> bool:
    """Stage 3: CAS sync of shared `herdr-app` document + minimal-change `hc label`
    + bilateral read-back verification with at most 1 bounded reconvergence."""
    if not expected_live_addrs_by_role:
        log("錯誤: 0 個可用的 live 受管 terminal，中止並不寫入空 space")
        return False

    stage3_deadline = time.monotonic() + STAGE3_BUDGET
    commit_attempts_used = 0
    reconvergence_used = 0
    pre_reset_tab_ids = doc_preflight["pre_reset_tab_ids"]
    live_by_role_local = {role: local_terminal_id(addr) for role, addr in expected_live_addrs_by_role.items()}
    live_managed_local_ids = set(live_by_role_local.values())

    def _expected_title(role: str) -> str:
        # Tab 1 opencode / codex 以 HC_TERMINAL_ID (local address) 作為 pane title 與 herdr.title
        if role in ("opencode", "codex"):
            return live_by_role_local.get(role, ROLE_TITLES[role])
        return ROLE_TITLES[role]

    rpc: HcRpcClient | None = None

    def _close_rpc() -> None:
        nonlocal rpc
        if rpc is not None:
            rpc.close()
            rpc = None

    def _get_rpc() -> HcRpcClient:
        nonlocal rpc
        if rpc is None or rpc._closed or rpc._tainted:
            _close_rpc()
            client = HcRpcClient(default_timeout=5.0, hard_deadline=stage3_deadline, auto_hello=True)
            client.__enter__()
            rpc = client
        return rpc

    def _fetch_doc():
        return _get_rpc().doc_get("herdr-app", on=MACHINE or None, call_timeout=5.0, hard_deadline=stage3_deadline)

    def _analyze_doc(doc_val, path_info: dict):
        verr = validate_herdr_app_document(doc_val)
        if verr is not None:
            return None, f"herdr-app 文件型別驗證失敗: {verr}"

        doc_spaces = doc_val.get("spaces", []) if isinstance(doc_val, dict) else []
        target_idx, target_space, _managed_entries, own_err = analyze_managed_ownership(
            doc_spaces, canonical_cwd, path_info=path_info
        )
        if own_err is not None:
            return None, own_err

        if target_space is not None and space_has_non_terminal_or_floating(target_space):
            if not (RESET and FORCE):
                return (
                    None,
                    f"受管 space ({target_space.get('id')!r}) 含未授權之非 terminal mod 或 floating 內容，拒絕覆寫",
                )
            log(f"警告: 同 cwd 受管 space ({target_space.get('id')!r}) 含非 terminal mod 或 floating 內容，依 --reset --force 重建")

        retained_spaces, reserved_ids, dup_retained_space_ids, final_managed_idx = collect_retained_info(
            doc_spaces, target_idx
        )
        if dup_retained_space_ids:
            log(
                "警告: herdr-app 文件中非受管 space 之間存在重複 space.id "
                f"({', '.join(repr(x) for x in dup_retained_space_ids)})；保留原樣不阻擋受管流程"
            )

        final_total_spaces = len(retained_spaces) + 1
        if final_managed_idx >= HC_TUI_SPACE_LIMIT or final_total_spaces > HC_TUI_SPACE_LIMIT:
            return (
                None,
                f"受管 space 索引={final_managed_idx}／總空間數={final_total_spaces}，"
                f"超出 hc-tui@2004b71 前 {HC_TUI_SPACE_LIMIT} 個 space 可見與容量上限",
            )

        overlaps = find_cross_space_terminal_overlaps(retained_spaces, live_managed_local_ids)
        if overlaps:
            desc = ", ".join(f"space={sid!r} terminal={tid!r}" for sid, tid in overlaps)
            return None, f"其他保留 space 已引用受管 live terminal ({desc})，保留原文件並中止"

        expected_tabs = build_expected_tabs(live_by_role_local)
        if not expected_tabs:
            return None, "預期佈局無可用 tab（0 個 live 受管 terminal），禁止寫入空 space"

        matches_expected = False
        if (
            target_space is not None
            and space_matches_expected(
                target_space,
                final_managed_idx,
                expected_tabs,
                reserved_ids,
                canonical_cwd,
                total_spaces=final_total_spaces,
            )
        ):
            if RESET and pre_reset_tab_ids:
                obs_tids = {
                    t.get("id") for t in target_space.get("tabs") or []
                    if isinstance(t, dict) and isinstance(t.get("id"), str)
                }
                matches_expected = not bool(obs_tids & pre_reset_tab_ids)
            else:
                matches_expected = True

        return {
            "doc_spaces": doc_spaces,
            "target_idx": target_idx,
            "target_space": target_space,
            "reserved_ids": reserved_ids,
            "final_managed_idx": final_managed_idx,
            "expected_tabs": expected_tabs,
            "matches_expected": matches_expected,
        }, None

    try:
        while True:
            # --- Phase A: CAS Loop ---
            confirmed_space_id = ""
            confirmed_tab_ids_by_role: dict[str, str] = {}
            did_write_doc = False
            pre_label_already_verified = False
            confirmed_doc_val = None
            terms_by_addr: dict[str, dict] = {}

            while True:
                if time.monotonic() >= stage3_deadline:
                    log("錯誤: 結果未驗證 — 階段三總期限已耗盡，未啟動新請求")
                    return False

                _snap, terms_by_addr, _all_live_local_ids, path_info, doc_result, inv_err = _query_stage3_snapshot(
                    stage3_deadline,
                    expected_live_addrs_by_role,
                    anchored_target_cwd,
                    canonical_cwd,
                    target_names_by_role,
                    target_names,
                    baseline_resolved_paths,
                    fetch_doc_fn=_fetch_doc,
                )
                if inv_err is not None:
                    log(f"錯誤: 結果未驗證 — 階段三讀回與核對失敗: {inv_err}")
                    return False
                doc_val, base_ver = doc_result

                analysis, hard_err = _analyze_doc(doc_val, path_info)
                if hard_err is not None:
                    log(f"錯誤: 結果未驗證 — {hard_err}")
                    return False

                if analysis["matches_expected"]:
                    confirmed_space_id = analysis["target_space"]["id"]
                    confirmed_tab_ids_by_role = extract_tab_ids_by_role(analysis["target_space"], live_by_role_local)
                    confirmed_doc_val = doc_val
                    did_write_doc = False
                    break

                if commit_attempts_used >= STAGE3_MAX_COMMITS:
                    log(f"錯誤: 結果未驗證 — doc.set('herdr-app') 提交配額已耗盡 ({commit_attempts_used}/{STAGE3_MAX_COMMITS})")
                    return False

                if time.monotonic() >= stage3_deadline:
                    log("錯誤: 結果未驗證 — 階段三總期限已耗盡，未發起新的 doc.set")
                    return False

                new_doc, planned_sp_id, planned_tab_map, new_managed_sp, reallocated = build_updated_document(
                    doc_val,
                    analysis["target_idx"],
                    analysis["target_space"],
                    set(),
                    analysis["expected_tabs"],
                    analysis["reserved_ids"],
                    canonical_cwd,
                    live_by_role_local,
                )
                if reallocated:
                    log(f"警告: 既有同 cwd 受管 space ID 與保留資料碰撞或格式不符，已重新分配新 ID: {planned_sp_id}")

                commit_attempts_used += 1
                try:
                    new_ver = _get_rpc().doc_set(
                        "herdr-app",
                        new_doc,
                        base_ver,
                        on=MACHINE or None,
                        call_timeout=5.0,
                        hard_deadline=stage3_deadline,
                    )
                    log(
                        f"已提交 herdr-app document (version {base_ver} -> {new_ver}, "
                        f"attempt {commit_attempts_used}/{STAGE3_MAX_COMMITS}, space={planned_sp_id})"
                    )
                    confirmed_space_id = planned_sp_id
                    confirmed_tab_ids_by_role = planned_tab_map
                    did_write_doc = True
                    break
                except HcRpcError as exc:
                    if exc.kind == "conflict":
                        log(
                            f"警告: doc.set('herdr-app') 版本衝突 (attempt {commit_attempts_used}/{STAGE3_MAX_COMMITS}): "
                            f"{exc.message}"
                        )
                        if time.monotonic() >= stage3_deadline:
                            log("錯誤: 結果未驗證 — 階段三總期限已耗盡，中止 CAS 重試")
                            return False
                        continue

                    if exc.is_local_timeout:
                        log("警告: doc.set('herdr-app') 本機逾時，禁止盲目重送，於剩餘期限內執行 doc.get 對帳...")
                        _close_rpc()
                        if time.monotonic() >= stage3_deadline:
                            log("錯誤: 結果未驗證 — 階段三總期限已耗盡，無法對帳 doc.set 逾時")
                            return False

                        _rec_snap, rec_terms_by_addr, _rec_all_live, rec_pinfo, rec_doc_res, rec_inv_err = _query_stage3_snapshot(
                            stage3_deadline,
                            expected_live_addrs_by_role,
                            anchored_target_cwd,
                            canonical_cwd,
                            target_names_by_role,
                            target_names,
                            baseline_resolved_paths,
                            fetch_doc_fn=_fetch_doc,
                        )
                        if rec_inv_err is not None:
                            log(f"錯誤: 結果未驗證 — doc.set 逾時對帳失敗: {rec_inv_err}")
                            return False
                        rec_val, rec_ver = rec_doc_res

                        rec_analysis, rec_hard_err = _analyze_doc(rec_val, rec_pinfo)
                        reconciled = False
                        if rec_ver > base_ver and rec_hard_err is None and rec_analysis["matches_expected"]:
                            rec_tspace = rec_analysis["target_space"]
                            if rec_tspace is not None and json_exact_equal(rec_tspace, new_managed_sp):
                                reconciled = True

                        if reconciled:
                            log(
                                f"對帳確認: doc.set('herdr-app') 逾時請求已成功提交 "
                                f"(version {base_ver} -> {rec_ver}, attempt {commit_attempts_used}/{STAGE3_MAX_COMMITS})"
                            )
                            confirmed_space_id = rec_analysis["target_space"]["id"]
                            confirmed_tab_ids_by_role = extract_tab_ids_by_role(
                                rec_analysis["target_space"], live_by_role_local
                            )
                            terms_by_addr = rec_terms_by_addr
                            did_write_doc = True
                            pre_label_already_verified = True
                            break

                        reason_detail = f", safety_err={rec_hard_err}" if rec_hard_err else ""
                        log(
                            f"錯誤: 結果未驗證 — doc.set('herdr-app') 本機逾時後對帳未確認已提交 "
                            f"(base={base_ver}, observed={rec_ver}{reason_detail})"
                        )
                        return False

                    log(f"錯誤: 結果未驗證 — doc.set('herdr-app') 失敗 (kind={exc.kind}): {exc.message}")
                    return False

            # --- Phase B: Pre-label latest-document & terminal safety gate, then minimal `hc label` ---
            if not pre_label_already_verified:
                _snap, terms_by_addr, _pre_all_live, pre_pinfo, pre_doc_res, inv_err = _query_stage3_snapshot(
                    stage3_deadline,
                    expected_live_addrs_by_role,
                    anchored_target_cwd,
                    canonical_cwd,
                    target_names_by_role,
                    target_names,
                    baseline_resolved_paths,
                    fetch_doc_fn=_fetch_doc,
                )
                if inv_err is not None:
                    log(f"錯誤: 結果未驗證 — 補標前讀回與核對失敗: {inv_err}")
                    return False
                pre_doc, _pre_ver = pre_doc_res

                pre_analysis, pre_hard_err = _analyze_doc(pre_doc, pre_pinfo)
                if pre_hard_err is not None:
                    log(f"錯誤: 結果未驗證 — 補標前文件安全閘門失敗: {pre_hard_err}")
                    return False

                if not pre_analysis["matches_expected"]:
                    if reconvergence_used >= 1:
                        log("錯誤: 結果未驗證 — 補標前最新文件已漂移且已用盡有界再收斂 (1/1)")
                        return False
                    if time.monotonic() >= stage3_deadline:
                        log("錯誤: 結果未驗證 — 補標前最新文件已漂移且階段三總期限已耗盡")
                        return False
                    if commit_attempts_used >= STAGE3_MAX_COMMITS:
                        log(
                            f"錯誤: 結果未驗證 — 補標前最新文件已漂移，再收斂需寫入文件但配額已耗盡 "
                            f"({commit_attempts_used}/{STAGE3_MAX_COMMITS})"
                        )
                        return False
                    reconvergence_used += 1
                    log(
                        f"警告: 補標前最新文件偵測到純佈局漂移，未送出陳舊標籤，執行有界再收斂 ({reconvergence_used}/1)..."
                    )
                    continue

                confirmed_space_id = pre_analysis["target_space"]["id"]
                confirmed_tab_ids_by_role = extract_tab_ids_by_role(
                    pre_analysis["target_space"], live_by_role_local
                )

            label_failed = False
            for spec in MANAGED_SPECS:
                role = spec["role"]
                if role not in expected_live_addrs_by_role:
                    continue
                addr = expected_live_addrs_by_role[role]
                term = terms_by_addr[addr]
                cur_labels = term.get("labels") or {}
                exp_space = confirmed_space_id
                exp_tab = confirmed_tab_ids_by_role.get(role, "")
                exp_title = _expected_title(role)

                to_set = []
                if cur_labels.get("herdr.space") != exp_space:
                    to_set.append(f"herdr.space={exp_space}")
                if cur_labels.get("herdr.tab") != exp_tab:
                    to_set.append(f"herdr.tab={exp_tab}")
                if cur_labels.get("herdr.title") != exp_title:
                    to_set.append(f"herdr.title={exp_title}")
                cur_seen = cur_labels.get("herdr.seen")
                fixed_seen = False
                if not is_valid_herdr_seen(cur_seen):
                    log(f"警告: {role} ({addr}) 的 herdr.seen={cur_seen!r} 缺失或非合法 u64，補寫 herdr.seen=0")
                    to_set.append("herdr.seen=0")
                    fixed_seen = True

                if not to_set:
                    continue

                if time.monotonic() >= stage3_deadline:
                    log(f"錯誤: 階段三總期限已耗盡，未對 {role} ({addr}) 發起 hc label")
                    label_failed = True
                    break

                rc, _out, err = run_with_timeout(
                    [HC_BIN, "label", addr] + to_set,
                    call_timeout=5.0,
                    hard_deadline=stage3_deadline,
                )
                if rc != 0:
                    log(
                        f"警告: hc label {addr} {' '.join(to_set)} 失敗或逾時 (exit={rc}"
                        + (f", {err.strip()}" if err.strip() else "")
                        + ")，以 hc get 對帳..."
                    )
                    g_info, g_err = hc_json(
                        "get",
                        ["get", addr, "--json"],
                        call_timeout=3.0,
                        hard_deadline=stage3_deadline,
                        expected_address=addr,
                    )
                    reconciled_label = False
                    if g_err is None and g_info["state"] == "live":
                        g_paths = {anchored_target_cwd}
                        if g_info.get("cwd"):
                            g_paths.add(g_info["cwd"])
                        g_ws = (g_info.get("labels") or {}).get("workspace_cwd", "")
                        if g_ws:
                            g_paths.add(g_ws)
                        g_pinfo, g_perr = resolve_paths_on_core(
                            g_paths,
                            baseline_resolved_paths,
                            anchored_target_cwd=anchored_target_cwd,
                            canonical_cwd=canonical_cwd,
                            hard_deadline=stage3_deadline,
                        )
                        if g_perr is None and is_managed_same_cwd(g_info, canonical_cwd, g_pinfo):
                            gl = g_info["labels"]
                            if (
                                gl.get("herdr.space") == exp_space
                                and gl.get("herdr.tab") == exp_tab
                                and gl.get("herdr.title") == exp_title
                                and (not fixed_seen or is_valid_herdr_seen(gl.get("herdr.seen")))
                            ):
                                reconciled_label = True
                    if reconciled_label:
                        log(f"對帳確認: {role} ({addr}) labels 已生效")
                    else:
                        log(f"錯誤: {role} ({addr}) labels 未生效或 terminal 已結束，記錄錯誤並續查其餘")
                        label_failed = True

            if label_failed:
                log("錯誤: 結果未驗證 — 部分受管 terminal 補標失敗或未生效，請重跑以自動修復")
                return False

            # --- Phase C: Final Bilateral Read-Back Verification ---
            if time.monotonic() >= stage3_deadline:
                log("錯誤: 結果未驗證 — 階段三總期限已耗盡，無法完成最終雙邊讀回驗證")
                return False

            _obs_snap, obs_terms_by_addr, obs_all_live_local_ids, obs_pinfo, obs_doc_res, obs_inv_err = _query_stage3_snapshot(
                stage3_deadline,
                expected_live_addrs_by_role,
                anchored_target_cwd,
                canonical_cwd,
                target_names_by_role,
                target_names,
                baseline_resolved_paths,
                fetch_doc_fn=_fetch_doc,
            )
            if obs_inv_err is not None:
                log(f"錯誤: 結果未驗證 — 最終雙邊讀回失敗: {obs_inv_err}")
                return False
            obs_doc, obs_ver = obs_doc_res

            obs_analysis, obs_hard_err = _analyze_doc(obs_doc, obs_pinfo)
            if obs_hard_err is not None:
                log(f"錯誤: 結果未驗證 — 最終雙邊讀回文件不變量失敗: {obs_hard_err}")
                return False

            doc_drift = not obs_analysis["matches_expected"]
            label_drift = False
            obs_sp = obs_analysis["target_space"]
            obs_sp_id = ""
            if not doc_drift and obs_sp is not None:
                obs_sp_id = obs_sp["id"]
                obs_tab_map = extract_tab_ids_by_role(obs_sp, live_by_role_local)
                for role, addr in expected_live_addrs_by_role.items():
                    lbls = obs_terms_by_addr[addr].get("labels") or {}
                    if (
                        lbls.get("herdr.space") != obs_sp_id
                        or lbls.get("herdr.tab") != obs_tab_map.get(role)
                        or lbls.get("herdr.title") != _expected_title(role)
                        or not is_valid_herdr_seen(lbls.get("herdr.seen"))
                    ):
                        label_drift = True
                        break

            if not doc_drift and not label_drift:
                orphans = find_orphan_historical_managed_spaces(
                    obs_analysis["doc_spaces"], canonical_cwd, obs_all_live_local_ids, path_info=obs_pinfo
                )
                if orphans:
                    desc = ", ".join(f"id={sid!r} (cwd={ocwd})" for sid, ocwd in orphans)
                    log(
                        f"提示: 偵測到已無 live terminal 之孤兒歷史受管 space（已安全保留，可於客戶端手動移除）: {desc}"
                    )
                tab_names = [t.get("name", "") for t in (obs_sp.get("tabs") or [])] if obs_sp else []
                log(
                    f"佈局同步完成: herdr-app version={obs_ver} space={obs_sp_id} "
                    f"tabs={len(tab_names)} ({', '.join(tab_names)})"
                )
                return True

            # Drift detected: allow at most 1 bounded reconvergence if all invariants & budget permit.
            if reconvergence_used >= 1:
                log(
                    f"錯誤: 結果未驗證 — 有界再收斂 (1/1) 後雙邊讀回仍不一致 "
                    f"(doc_drift={doc_drift}, label_drift={label_drift})"
                )
                return False
            if time.monotonic() >= stage3_deadline:
                log("錯誤: 結果未驗證 — 階段三總期限已耗盡，無法執行有界再收斂")
                return False
            if doc_drift and commit_attempts_used >= STAGE3_MAX_COMMITS:
                log(
                    f"錯誤: 結果未驗證 — 再收斂需寫入文件但 doc.set 配額已耗盡 "
                    f"({commit_attempts_used}/{STAGE3_MAX_COMMITS})"
                )
                return False

            reconvergence_used += 1
            log(
                f"警告: 雙邊讀回偵測到純佈局/標籤漂移 (doc_drift={doc_drift}, label_drift={label_drift})，"
                f"執行有界再收斂 ({reconvergence_used}/1)..."
            )
    finally:
        _close_rpc()


def main() -> int:
    global TARGET_CWD, ANCHORED_TARGET_CWD, CANONICAL_CWD

    # 0. Acquire single-process kernel flock(2) on FD 9 (O_CLOEXEC).
    acquire_lock_in_process()

    # 1. Verify local client core is reachable with strict status schema.
    _status, st_err = hc_json("status", ["server", "status", "--json"], call_timeout=3.0)
    if st_err is not None:
        log(f"錯誤: herdr-core 無法存取或回應異常 ({st_err})；請檢查 `hc server status`")
        return 1

    # 1.5. When remote --on and relative --cwd, verify machine readiness first so unknown/disconnected gives clear error.
    if MACHINE and not RAW_TARGET_CWD.startswith("/"):
        _pre_ls, pre_ls_err = hc_json("ls", ["ls", "--all", "--json"], call_timeout=3.0)
        if pre_ls_err is not None:
            log(f"錯誤: 遠端目標機器狀態驗證失敗 ({pre_ls_err})；中止於任何變更前")
            return 1

    # 2. Anchor raw CWD preserving symlinks/'.'/'..' segments and probe target Core.
    anchored_target_cwd, anchor_err = anchor_target_cwd(RAW_TARGET_CWD)
    if anchor_err is not None:
        log(f"錯誤: {anchor_err}；中止於任何變更前")
        return 1

    probe, probe_err = probe_core_tools(anchored_target_cwd)
    if probe_err is not None:
        log(f"錯誤: {probe_err}；中止於任何變更前")
        return 1
    if not probe["cwd_ok"]:
        log(f"錯誤: 目標工作目錄不存在或無法存取 ({anchored_target_cwd!r}): {probe.get('cwd_err') or 'not a directory'}")
        return 1

    ANCHORED_TARGET_CWD = anchored_target_cwd
    CANONICAL_CWD = probe["canonical_cwd"]
    TARGET_CWD = CANONICAL_CWD
    baseline_resolved_paths: dict[str, tuple[str, str | None]] = {
        ANCHORED_TARGET_CWD: ("existing_dir", CANONICAL_CWD)
    }
    target_names_by_role, _target_name_to_role, target_names = build_target_names(CANONICAL_CWD)
    probed_tools = probe["tools"]

    resolved_bins: dict[str, str | None] = {}
    tool_available: dict[str, bool] = {}
    for spec in MANAGED_SPECS:
        b, ok = resolve_spec_bin(spec, probed_tools)
        resolved_bins[spec["role"]] = b
        tool_available[spec["role"]] = ok

    # 3. Unified Read-Only Preflight: ls1 -> ls2 -> hello+doc.get -> batch resolve -> hc get enrichment.
    def _preflight_fetch_doc():
        with HcRpcClient(default_timeout=5.0) as rpc:
            return rpc.doc_get("herdr-app", on=MACHINE or None, call_timeout=5.0)

    snap, preflight_pinfo, doc_result, merge_err = query_target_snapshot_merged(
        canonical_cwd=CANONICAL_CWD,
        target_names=target_names,
        anchored_target_cwd=ANCHORED_TARGET_CWD,
        baseline_resolved_paths=baseline_resolved_paths,
        fetch_doc_fn=_preflight_fetch_doc,
        call_timeout=3.0,
    )
    if merge_err is not None:
        if merge_err.startswith("RPC_ERROR:"):
            _, kind, msg = merge_err.split(":", 2)
            fake_exc = HcRpcError(kind, msg)
            log(f"錯誤: 前置唯讀 herdr-app 文件能力檢核失敗 (kind={kind}): {msg}{_format_rpc_error_hint(fake_exc)}（未執行任何變更）")
        else:
            log(f"錯誤: 預檢快照與路徑核對失敗 ({merge_err})；請檢查 `hc server status`（未執行任何變更）")
        return 1

    doc_val, doc_ver = doc_result
    clear_queue, kept_live_roles, doc_preflight, pf_msgs = preflight_validate_terminals_and_doc(
        snap=snap,
        doc_val=doc_val,
        doc_ver=doc_ver,
        path_info=preflight_pinfo,
        canonical_cwd=CANONICAL_CWD,
        target_names_by_role=target_names_by_role,
        target_names=target_names,
        tool_available=tool_available,
    )
    if pf_msgs is not None:
        for m in pf_msgs:
            log(m)
        return 1

    # 4. Stage 1 — Clear Phase (per-item doc + get + path re-verification BEFORE clearing each item).
    has_error = False
    blocked_roles: set[str] = set()
    ordered_clear = [i for i in clear_queue if i["is_strict_clear"]] + [i for i in clear_queue if not i["is_strict_clear"]]
    cleared_items: list[str] = []

    for idx, item in enumerate(ordered_clear):
        pre_err = verify_before_clear_item(
            item=item,
            remaining_clear_items=ordered_clear[idx:],
            anchored_target_cwd=ANCHORED_TARGET_CWD,
            canonical_cwd=CANONICAL_CWD,
            target_names_by_role=target_names_by_role,
            target_names=target_names,
            baseline_resolved_paths=baseline_resolved_paths,
        )
        if pre_err is not None:
            remaining = [f"{r['name'] or '-'}({r['address']})" for r in ordered_clear[idx:]]
            log(f"錯誤: 階段一中途安全檢查攔截，立即停止清理（不進入建立與佈局階段）: {pre_err}")
            log(f"  - 已清理項目: {', '.join(cleared_items) if cleared_items else '(無)'}")
            log(f"  - 保留未清項目: {', '.join(remaining)}")
            return 1

        ok = clear_terminal_item(item)
        if not ok:
            if item["is_strict_clear"]:
                remaining = [f"{r['name'] or '-'}({r['address']})" for r in ordered_clear[idx:]]
                log(f"錯誤: 衝突／損毀項目 {item['name'] or '-'} ({item['address']}) 清除失敗，中止並不進入建立階段")
                log(f"  - 已清理項目: {', '.join(cleared_items) if cleared_items else '(無)'}")
                log(f"  - 保留未清項目: {', '.join(remaining)}")
                return 1
            log(f"警告: 同 cwd 項目 {item['name'] or '-'} ({item['address']}) 清除失敗，禁止重建角色 {item['role']}")
            blocked_roles.add(item["role"])
            has_error = True
        else:
            cleared_items.append(f"{item['name'] or '-'}({item['address']})")

    # Refresh pre-create snapshot strictly if Stage 1 performed any changes.
    current_addresses = {t["address"] for t in snap["terminals"]}
    if ordered_clear:
        post_clear_snap, post_pinfo, _post_doc, post_err = query_target_snapshot_merged(
            canonical_cwd=CANONICAL_CWD,
            target_names=target_names,
            anchored_target_cwd=ANCHORED_TARGET_CWD,
            baseline_resolved_paths=baseline_resolved_paths,
            call_timeout=5.0,
        )
        if post_err is not None:
            log(f"錯誤: 階段一清除後無法取得完整快照以驗證清除狀態 ({post_err})，中止並不進入建立階段")
            return 1
        post_addrs = {t["address"] for t in post_clear_snap["terminals"]}
        lingering_strict = [i["address"] for i in ordered_clear if i["is_strict_clear"] and i["address"] in post_addrs]
        if lingering_strict:
            log(f"錯誤: 階段一後衝突／損毀項目仍存在 ({', '.join(lingering_strict)})，中止並不進入建立階段")
            return 1
        for t in post_clear_snap["terminals"]:
            cat, _role, ferr = classify_terminal_record(
                t, CANONICAL_CWD, target_names_by_role, target_names, post_pinfo
            )
            if cat in ("fatal", "same_cwd_corrupted", "unmanaged_conflict"):
                log(
                    f"錯誤: 階段一清除後偵測到新的衝突或異常項目 ({cat}: {t.get('name') or '-'} {t['address']}"
                    + (f", {ferr}" if ferr else "")
                    + ")，中止並不進入建立階段"
                )
                return 1
        current_addresses = post_addrs

    # 5. Stage 2 — Create Phase.
    expected_live_roles = set(kept_live_roles.keys())
    newly_created_addrs: dict[str, str] = {}

    for spec in MANAGED_SPECS:
        role = spec["role"]
        tname = target_names_by_role[role]
        if role in kept_live_roles:
            log(f"已存在同 cwd 受管 live terminal，略過: {kept_live_roles[role].get('name')} ({kept_live_roles[role]['address']}, role={role})")
            continue
        if role in blocked_roles:
            log(f"警告: {role} ({tname}) 於階段一清除失敗，略過建立")
            continue
        if not tool_available[role]:
            log(f"警告: 目標 Core 缺少工具 ({'/'.join(spec['tools'])})，降級略過: {role} ({tname})")
            continue

        pre_addrs = set(current_addresses)
        run_cmd = [
            HC_BIN, "run", "--bg", "--no-parent", "--no-notify",
            "--name", tname,
        ] + ON_ARGS + [
            "--cwd", CANONICAL_CWD,
            "--label", "managed_by=init-workspace",
            "--label", f"role={role}",
            "--label", f"workspace_cwd={CANONICAL_CWD}",
            "--label", "herdr.seen=0",
            "--label", f"herdr.title={spec['title']}",
        ]
        if role != "shell":
            run_cmd += ["--", resolved_bins[role]] + spec["args"]

        log(f"建立 terminal: {tname}" + (f" ({resolved_bins[role]})" if role != "shell" else " (Core 預設 shell)"))
        rc, out, err = run_with_timeout(run_cmd, call_timeout=10.0)
        created_addr = None

        if rc == 124:
            log(f"警告: hc run {tname} 本機逾時 (124)，重查完整清單進行對帳（絕不盲目重送）...")
            rec_snap, rec_err = query_target_snapshot(call_timeout=5.0, enrich_managed=True, target_names=target_names)
            if rec_err is not None or rec_snap["hidden_finished"] != 0:
                log(f"錯誤: hc run {tname} 逾時後無法對帳 ({rec_err or 'hidden_finished != 0'})")
                has_error = True
                continue
            current_addresses = {t["address"] for t in rec_snap["terminals"]}
            rec_paths = {ANCHORED_TARGET_CWD}
            for t in rec_snap["terminals"]:
                if t["cwd"]:
                    rec_paths.add(t["cwd"])
                ws = (t.get("labels") or {}).get("workspace_cwd", "")
                if ws:
                    rec_paths.add(ws)
            rec_pinfo, rec_perr = resolve_paths_on_core(
                rec_paths,
                baseline_resolved_paths,
                anchored_target_cwd=ANCHORED_TARGET_CWD,
                canonical_cwd=CANONICAL_CWD,
            )
            if rec_perr is not None:
                log(f"錯誤: hc run {tname} 逾時對帳路徑檢查失敗 ({rec_perr})")
                has_error = True
                continue
            for t in rec_snap["terminals"]:
                labels = t.get("labels") or {}
                if (
                    t["state"] == "live"
                    and t.get("name") == tname
                    and t["address"] not in pre_addrs
                    and labels.get("managed_by") == "init-workspace"
                    and labels.get("role") == role
                    and is_managed_same_cwd(t, CANONICAL_CWD, rec_pinfo)
                ):
                    created_addr = t["address"]
                    break
            if created_addr:
                log(f"對帳確認: {tname} 已成功建立 ({created_addr})")
            else:
                log(f"錯誤: 對帳未發現符合標籤與 cwd 之新建 live terminal: {tname}")
                has_error = True
                continue
        elif rc != 0:
            log(f"錯誤: hc run {tname} 失敗 (exit={rc}" + (f", {err.strip()}" if err.strip() else "") + ")")
            has_error = True
            continue
        else:
            if out.strip():
                try:
                    ro = json.loads(out)
                    if isinstance(ro, dict) and isinstance(ro.get("address"), str) and ro["address"]:
                        created_addr = ro["address"]
                except Exception:
                    pass
            if not created_addr:
                post_run_snap, post_run_err = query_target_snapshot(
                    call_timeout=5.0, enrich_managed=False, target_names=target_names
                )
                if post_run_err is None:
                    current_addresses = {t["address"] for t in post_run_snap["terminals"]}
                    for t in post_run_snap["terminals"]:
                        if t["state"] == "live" and t.get("name") == tname and t["address"] not in pre_addrs:
                            created_addr = t["address"]
                            break
            if created_addr:
                current_addresses.add(created_addr)

        expected_live_roles.add(role)
        if created_addr:
            newly_created_addrs[role] = created_addr

        if role == "openspec" and created_addr:
            nav_ok = auto_open_openspec_tasks(created_addr, probed_tools.get("openspec"))
            if not nav_ok:
                has_error = True

    # 6. Final Snapshot & Strict Consistency Verification (before Stage 3).
    final_snap, final_pinfo, _final_doc, final_err = query_target_snapshot_merged(
        canonical_cwd=CANONICAL_CWD,
        target_names=target_names,
        anchored_target_cwd=ANCHORED_TARGET_CWD,
        baseline_resolved_paths=baseline_resolved_paths,
        call_timeout=5.0,
    )
    if final_err is not None:
        log(f"錯誤: 結果未驗證 — 無法取得或驗證最終 hc ls 合併快照 ({final_err})")
        return 1

    log("最終目標 terminals 快照:")
    for t in final_snap["terminals"]:
        log(f"  - {t['address']} name={t.get('name') or '-'} state={t['state']} cwd={t['cwd']}")

    final_managed_live_roles: set[str] = set()
    final_managed_live_addrs: dict[str, str] = {}
    consistency_errors: list[str] = []
    for t in final_snap["terminals"]:
        cat, role, ferr = classify_terminal_record(
            t, CANONICAL_CWD, target_names_by_role, target_names, final_pinfo
        )
        if cat == "fatal":
            consistency_errors.append(ferr or f"受管 terminal 異常: {t['address']}")
            continue
        if cat in ("other_cwd", "unrelated"):
            continue
        if cat in ("same_cwd_corrupted", "unmanaged_conflict"):
            consistency_errors.append(
                f"偵測到異常或延遲生效之非預期項目 ({cat}): {t.get('name') or '-'} ({t['address']}, state={t['state']}, cwd={t['cwd']})"
            )
            continue
        if t["state"] == "finished":
            consistency_errors.append(
                f"偵測到未清理或提前結束之同 cwd 受管 finished 記錄: {t.get('name')} ({t['address']})"
            )
            continue
        if t["state"] == "live":
            if role in final_managed_live_roles:
                consistency_errors.append(
                    f"偵測到重複之同 cwd 受管 live terminal: role={role} ({t['address']})"
                )
            elif role not in expected_live_roles:
                consistency_errors.append(
                    f"偵測到非預期之額外同 cwd 受管 live terminal: role={role} ({t['address']})"
                )
            else:
                final_managed_live_roles.add(role)
                final_managed_live_addrs[role] = t["address"]

    for exp_role in sorted(expected_live_roles):
        if exp_role not in final_managed_live_roles:
            consistency_errors.append(f"預期為 live 之受管 terminal 未出現於最終快照: {exp_role}")

    if consistency_errors:
        log("錯誤: 結果未驗證 — 最終快照核對發現不一致:")
        for ce in consistency_errors:
            log(f"  - {ce}")
        return 1

    if not final_managed_live_addrs:
        log("錯誤: 0 個可用的 live 受管 terminal，中止且不寫入空 space")
        return 1

    # 7. Stage 3 — Shared `herdr-app` document CAS sync, minimal `hc label` & bilateral read-back.
    stage3_ok = sync_herdr_app_layout(
        doc_preflight,
        final_managed_live_addrs,
        ANCHORED_TARGET_CWD,
        CANONICAL_CWD,
        target_names_by_role,
        target_names,
        baseline_resolved_paths,
    )
    if not stage3_ok:
        return 1

    if has_error:
        log("警告: 工作區未完整初始化（部分操作失敗或逾時），回傳非零退出碼")
        return 1

    log(f"完成: 已就緒 {len(final_managed_live_roles)} 個受管 live terminals ({', '.join(sorted(final_managed_live_roles))})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
PY
