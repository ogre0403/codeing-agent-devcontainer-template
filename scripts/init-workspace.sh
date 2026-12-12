#!/usr/bin/env bash
# init-workspace.sh — 初始化 Herdr workspace 為三 tab 佈局
#
# 需求:
#   Tab1: 左右兩個 agent (左:右 = 2:1)
#     - 左: opencode --auto
#     - 右: codex  --dangerously-bypass-approvals-and-sandbox
#   Tab2: 上二下一個 panel (共 3 pane, 上:下 = 2:1)
#     - 上左: herdr tree view plugin  (herdr-file-viewer)
#     - 上右: herdr openspec plugin   (herdr-openspec)
#     - 下:   shell 執行 git-igitt (相容 git-igtii 拼字)
#   Tab3: 普通 shell
#
# 呼叫者脫離（Detached 卸載）保證:
#   腳本可在 workspace 任意 tab 的任意 shell 執行（包含即將被關閉或內容被覆蓋的 pane），
#   當偵測到呼叫者 pane 處於危險（待關閉集合或錨點將被 pane run / plugin pane open 內容覆蓋）
#   時，會以 Detached 卸載 方式將重建邏輯移至安全的背景 session（setsid）執行，
#   原呼叫者立即返回並提示追蹤日誌，剩餘流程在安全載體中持續至完成。
#   此機制透過 HERDR_PANE_ID 優先偵測呼叫者，fallback 以 pane list 推斷，
#   無法可靠推斷時採保守策略視為危險。
#
# herdr-file-viewer 設定注入:
#   當以二進位直跑 herdr-file-viewer 時，會先以 `herdr plugin config-dir herdr-file-viewer`
#   取得設定目錄並以 HERDR_PLUGIN_CONFIG_DIR 環境變數注入後執行，確保讀取
#   /opt/herdr/plugins/config/herdr-file-viewer/config.toml 的 baseline、syntax 等設定。
#   若以 `herdr plugin pane open` 啟動則由 Herdr 自動注入該變數。
#
# 用法:
#   ./scripts/init-workspace.sh              # 以目前 workspace 為目標
#   ./scripts/init-workspace.sh --workspace w1
#   ./scripts/init-workspace.sh --reset      # 先清理現有 tab 再重建
#   ./scripts/init-workspace.sh --dry-run    # 只印出將執行的動作
#
# 並發與冪等:
#   以 flock /tmp/init-workspace.lock 序列化，支援原子 mkdir fallback；
#   多次執行結果一致（數量/label/ratio/內容），pane_id 允許變更。
#
set -euo pipefail

HERDR_BIN="${HERDR_BIN_PATH:-herdr}"
WORKSPACE=""
RESET=false
DRY_RUN=false
CWD="$PWD"
OPENSPEC_AUTO_OPEN="${OPENSPEC_AUTO_OPEN:-true}"
OPENSPEC_TASKS_TAB="${OPENSPEC_TASKS_TAB:-4}"
# 內部 Detached 旗標（不顯示於 usage，僅供 --internal-detached 使用）
_INTERNAL_DETACHED=false
# 由 setsid 背景任務設定，標記已處於安全載體，跳過二次卸載檢查
# _INIT_WORKSPACE_DETACHED 在 Detached 子進程內為 1，透過 env -u 隔離避免洩漏至新創 pane
_SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/$(basename "${BASH_SOURCE[0]}" 2>/dev/null || echo "init-workspace.sh")"
if [[ ! -f "$_SCRIPT_PATH" ]]; then
  _SCRIPT_PATH="$0"
fi

usage() {
  cat <<'EOF'
Usage: init-workspace.sh [options]

Options:
  --workspace ID   指定 workspace ID (預設: 自動偵測目前 workspace)
  --cwd PATH       新 pane 的工作目錄 (預設: $PWD)
  --reset          先關閉多餘的 tab/pane 再重建 (destructive)
  --dry-run        只顯示將執行的 herdr 指令，不實際執行
  --no-openspec-auto-open  不自動打開 openspec 的第一個 active change 的 tasks 分頁
  --openspec-tasks-tab N   指定 tasks 分頁的數字鍵 (預設: 4)
  -h, --help       顯示此說明

呼叫者脫離（Detached 卸載）:
  腳本可在任意 pane 執行，當呼叫者 pane 即將被關閉或內容將被覆蓋時，
  會自動 Detached 卸載 至背景安全載體執行，確保完整重建。
  追蹤日誌位於 /tmp/init-workspace-detached-<pid>.log，
  透過 HERDR_PANE_ID 偵測呼叫者，設定注入 HERDR_PLUGIN_CONFIG_DIR 讀取 config.toml。

Examples:
  ./scripts/init-workspace.sh
  ./scripts/init-workspace.sh --reset
  ./scripts/init-workspace.sh --workspace w1 --cwd /workspaces/myproj
  ./scripts/init-workspace.sh --no-openspec-auto-open
  OPENSPEC_TASKS_TAB=5 ./scripts/init-workspace.sh
EOF
}

# 解析參數（含隱藏的 --internal-detached）
ORIG_ARGS=("$@")
while [[ $# -gt 0 ]]; do
  case "$1" in
    --workspace) WORKSPACE="$2"; shift 2 ;;
    --cwd)       CWD="$2"; shift 2 ;;
    --reset)     RESET=true; shift ;;
    --dry-run)   DRY_RUN=true; shift ;;
    --no-openspec-auto-open) OPENSPEC_AUTO_OPEN=false; shift ;;
    --openspec-tasks-tab) OPENSPEC_TASKS_TAB="$2"; shift 2 ;;
    --internal-detached) _INTERNAL_DETACHED=true; shift ;;
    -h|--help)   usage; exit 0 ;;
    --) shift; break ;;
    *) echo "未知參數: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# 若在 agent 內執行，靜默處理但 dry-run 優先顯示預覽
# 呼叫者脫離（Detached 卸載）與 agent 靜默的日誌皆需避免併發覆蓋
if [[ "${AGENT:-}" == "1" || -n "${AI_AGENT:-}" ]] || ps -o comm= -p $PPID 2>/dev/null | grep -qE "opencode|codex|claude"; then
  _AGENT_TS="$(date +%s%N 2>/dev/null || date +%s)"
  _AGENT_LOG="/tmp/init-workspace-agent-${_AGENT_TS}.log"
  if $DRY_RUN; then
    # dry-run 優先：不完全靜默，預覽輸出至日誌與 stderr 保持可觀測
    echo "[agent pane] dry-run 預覽模式，日誌 ${_AGENT_LOG}" >&2 | tee -a "$_AGENT_LOG" >/dev/null 2>&1 || true
    # 同時將後續輸出 tee 到日誌（不 exec 消失）
    exec > >(tee -a "$_AGENT_LOG") 2>&1
  else
    if [[ "${_INTERNAL_DETACHED:-false}" != "true" && -z "${_INIT_WORKSPACE_DETACHED:-}" ]]; then
      exec >"$_AGENT_LOG" 2>&1
      echo "[agent pane] 靜默執行中，詳細日誌 $_AGENT_LOG" >&2
    fi
  fi
fi


# 若已處於 Detached 模式，標記環境變數
if $_INTERNAL_DETACHED; then
  export _INIT_WORKSPACE_DETACHED=1
fi

# 全域狀態
CALLER_PANE=""
CALLER_DETECTED=false
WORKSPACE_CANDIDATE=""
HAS_ERROR=false
LOCK_ACQUIRED=false
LOCK_TYPE=""

# ---------- 前置檢查 ----------
if ! command -v "$HERDR_BIN" >/dev/null 2>&1; then
  echo "錯誤: 找不到 herdr (HERDR_BIN=$HERDR_BIN)，請確認 herdr 已安裝且在 PATH 中" >&2
  exit 1
fi

if [[ "${HERDR_ENV:-}" != "1" ]]; then
  echo "⚠ 警告: 不在 Herdr 環境內 (HERDR_ENV != 1)，部分功能可能無法使用" >&2
  echo "  請在 Herdr 的 pane 內執行此腳本，或先啟動 Herdr" >&2
fi

# ---------- herdr_json 含超時與重試 ----------
herdr_json() {
  local _attempt
  for _attempt in 1 2; do
    local _out _ec
    _out=""
    _ec=0
    if command -v timeout >/dev/null 2>&1; then
      set +e
      _out="$(timeout 3 "$HERDR_BIN" "$@" 2>/dev/null)"
      _ec=$?
      set -e
      if [[ $_ec -eq 124 ]]; then
        echo "警告: herdr $* 超時 (3s)，重試 ${_attempt}/2" >&2
        continue
      fi
    else
      # fallback: watchdog 方式
      local _tmp
      _tmp="$(mktemp /tmp/herdr_json.XXXXXX 2>/dev/null || echo /tmp/herdr_json.$$)"
      "$HERDR_BIN" "$@" >"$_tmp" 2>/dev/null &
      local _pid=$!
      local _waited=0
      while kill -0 $_pid 2>/dev/null; do
        sleep 0.2
        _waited=$((_waited + 1))
        if [[ $_waited -ge 15 ]]; then
          kill $_pid 2>/dev/null || true
          wait $_pid 2>/dev/null || true
          echo "警告: herdr $* 超時 (watchdog 3s)，重試 ${_attempt}/2" >&2
          rm -f "$_tmp"
          _out=""
          break
        fi
      done
      if kill -0 $_pid 2>/dev/null; then
        _out=""
      else
        wait $_pid 2>/dev/null || true
        _out="$(cat "$_tmp" 2>/dev/null || true)"
        rm -f "$_tmp"
      fi
    fi
    if [[ -z "$_out" ]]; then
      echo "警告: herdr $* 無輸出，重試 ${_attempt}/2" >&2
      continue
    fi
    # 檢查是否為合法 JSON (使用 printf 避免 echo 對特殊字元的解釋)
    if printf '%s' "$_out" | python3 -c "import json,sys; json.load(sys.stdin)" 2>/dev/null; then
      printf '%s' "$_out"
      return 0
    else
      echo "警告: herdr $* 回傳非 JSON，重試 ${_attempt}/2" >&2
      continue
    fi
  done
  # 兩次皆失敗
  return 1
}

# ---------- 並發鎖 ----------
acquire_lock() {
  local _lock_file="/tmp/init-workspace.lock"
  local _lock_dir="/tmp/init-workspace.lock.d"
  # 優先嘗試 flock (使用 fd 200 避免與 9 衝突)
  if command -v flock >/dev/null 2>&1; then
    exec 200>"$_lock_file" || true
    local _waited=0
    while ! flock -n 200 2>/dev/null; do
      if [[ $_waited -ge 50 ]]; then
        echo "警告: 無法取得 flock 鎖，等待逾時 (10s)" >&2
        return 1
      fi
      sleep 0.2
      _waited=$((_waited + 1))
    done
    LOCK_ACQUIRED=true
    LOCK_TYPE="flock"
    # 寫入 holder PID
    echo $$ >"$_lock_file.pid" 2>/dev/null || true
    return 0
  else
    # fallback: 原子 mkdir
    local _waited=0
    while ! mkdir "$_lock_dir" 2>/dev/null; do
      # 檢查陳舊鎖：若 holder PID 已不存在則清理
      if [[ -f "$_lock_dir/holder" ]]; then
        local _holder
        _holder="$(cat "$_lock_dir/holder" 2>/dev/null || true)"
        if [[ -n "$_holder" ]] && ! kill -0 "$_holder" 2>/dev/null; then
          echo "警告: 清理陳舊鎖 holder $_holder" >&2
          rm -rf "$_lock_dir" 2>/dev/null || true
          continue
        fi
      fi
      if [[ $_waited -ge 50 ]]; then
        echo "警告: 無法取得 mkdir 鎖，等待逾時 (10s)" >&2
        return 1
      fi
      sleep 0.2
      _waited=$((_waited + 1))
    done
    echo $$ >"$_lock_dir/holder" 2>/dev/null || true
    LOCK_ACQUIRED=true
    LOCK_TYPE="mkdir"
    return 0
  fi
}

release_lock() {
  if $LOCK_ACQUIRED; then
    if [[ "$LOCK_TYPE" == "flock" ]]; then
      flock -u 200 2>/dev/null || true
      exec 200>&- || true
      rm -f "/tmp/init-workspace.lock.pid" 2>/dev/null || true
    elif [[ "$LOCK_TYPE" == "mkdir" ]]; then
      rm -rf "/tmp/init-workspace.lock.d" 2>/dev/null || true
    fi
    LOCK_ACQUIRED=false
  fi
}
trap release_lock EXIT

# ---------- 解析 workspace ----------
if [[ -z "$WORKSPACE" ]]; then
  if [[ -n "${HERDR_WORKSPACE_ID:-}" ]]; then
    WORKSPACE="$HERDR_WORKSPACE_ID"
  else
    WORKSPACE="$(herdr_json workspace list 2>/dev/null | python3 -c "
import json,sys
try:
    data=json.load(sys.stdin)
    for w in data.get('result',{}).get('workspaces',[]):
        if w.get('focused'): print(w['workspace_id']); sys.exit(0)
    ws=data.get('result',{}).get('workspaces',[])
    if ws: print(ws[0]['workspace_id'])
except Exception: pass
" 2>/dev/null || true)"
  fi
fi
if [[ -z "$WORKSPACE" ]]; then
  echo "錯誤: 無法判斷 workspace ID，請用 --workspace 指定" >&2
  echo "  提示: 確認 HERDR_WORKSPACE_ID 已設定或 herdr workspace list 有 focused workspace" >&2
  exit 1
fi

# ---------- 呼叫者偵測 ----------
detect_caller_pane() {
  # 優先 HERDR_PANE_ID
  if [[ -n "${HERDR_PANE_ID:-}" ]]; then
    local _exists
    _exists="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid:
      print('1');sys.exit(0)
except Exception: pass
print('0')
" "$HERDR_PANE_ID" 2>/dev/null || echo 0)"
    if [[ "$_exists" == "1" ]]; then
      CALLER_PANE="$HERDR_PANE_ID"
      CALLER_DETECTED=true
      return 0
    fi
  fi
  # fallback: 以 pane list 中可用欄位推斷（workspace/tab/cwd/focused）
  local _inferred
  _inferred="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys,os
try:
  data=json.load(sys.stdin)
  panes=data.get('result',{}).get('panes',[])
  # 若只有 1 個 workspace 且 focused pane 唯一，則視為可推斷
  focused=[p for p in panes if p.get('focused')]
  if len(focused)==1:
    print(focused[0]['pane_id'])
    sys.exit(0)
  # 否則嘗試以 cwd 匹配（若 CWD 唯一對應一個 pane）
  cwd=os.environ.get('PWD','')
  if cwd:
    cand=[p for p in panes if p.get('cwd')==cwd or p.get('foreground_cwd')==cwd]
    if len(cand)==1:
      print(cand[0]['pane_id'])
      sys.exit(0)
  print('')
except Exception:
  print('')
" 2>/dev/null || true)"
  if [[ -n "$_inferred" ]]; then
    CALLER_PANE="$_inferred"
    CALLER_DETECTED=true
  else
    # 無法可靠推斷，採保守策略視為危險（不設定 CALLER_PANE 但標記未偵測）
    CALLER_PANE=""
    CALLER_DETECTED=false
  fi
}

# 檢查呼叫者是否在待關閉集合中
is_caller_in_danger() {
  local tab_id="$1"
  local desired="$2"
  # 若已在 Detached 模式，跳過檢查
  if [[ "${_INIT_WORKSPACE_DETACHED:-}" == "1" || "$_INTERNAL_DETACHED" == "true" ]]; then
    return 1
  fi
  # 若無法偵測呼叫者，保守視為危險（若該 tab 需要關閉任何 pane）
  if [[ -z "$CALLER_PANE" ]]; then
    # 若無法推斷但該 tab 確實需要收斂（數量 > desired），則視為潛在危險
    local _count
    _count="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$tab_id" 2>/dev/null || echo 0)"
    if [[ "$_count" -gt "$desired" ]]; then
      return 0
    fi
    # 即便數量一致，若呼叫者未知且該 tab 為 Tab2（強制重建），也視為危險
    # 由呼叫方決定是否額外檢查錨點覆蓋
    return 1
  fi
  # 取得待關閉集合
  local _to_close
  _to_close="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
desired=int(sys.argv[2])
caller=sys.argv[3]
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in panes[desired:]:
    if p['pane_id']==caller:
      print('danger');sys.exit(0)
except Exception: pass
print('safe')
" "$tab_id" "$desired" "$CALLER_PANE" 2>/dev/null || echo safe)"
  if [[ "$_to_close" == "danger" ]]; then
    return 0
  fi
  return 1
}

# 檢查呼叫者是否為錨點且將被內容覆蓋
is_anchor_in_danger() {
  local anchor_pane="$1"
  if [[ "${_INIT_WORKSPACE_DETACHED:-}" == "1" || "$_INTERNAL_DETACHED" == "true" ]]; then
    return 1
  fi
  if [[ -z "$CALLER_PANE" ]]; then
    # 無法推斷時保守視為危險
    return 0
  fi
  if [[ "$CALLER_PANE" == "$anchor_pane" ]]; then
    return 0
  fi
  return 1
}

# 檢查呼叫者是否在指定 tab 中（用於 tab 關閉前的危險檢查）
is_caller_in_tab() {
  local tab_id="$1"
  # 已在 Detached 模式則跳過檢查，避免循環卸載
  if [[ "${_INIT_WORKSPACE_DETACHED:-}" == "1" || "$_INTERNAL_DETACHED" == "true" ]]; then
    return 1
  fi
  if [[ -z "$CALLER_PANE" ]]; then
    # 無法推斷時，若該 tab 需要被關閉則保守視為危險（僅在非 Detached 模式）
    return 0
  fi
  local _in_tab
  _in_tab="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
caller=sys.argv[2]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab and p['pane_id']==caller:
      print('1'); sys.exit(0)
except Exception: pass
print('0')
" "$tab_id" "$CALLER_PANE" 2>/dev/null || echo 0)"
  if [[ "$_in_tab" == "1" ]]; then
    return 0
  fi
  return 1
}

# Detached 卸載
trigger_detached() {
  local _reason="$1"
  shift
  local _log="/tmp/init-workspace-detached-$$.log"
  if $DRY_RUN; then
    printf '[dry-run] 將卸載至背景: %s --internal-detached %s (原因: %s)\n' "$_SCRIPT_PATH" "${ORIG_ARGS[*]}" "$_reason" >&2
    printf '[dry-run] 日誌將寫入 %s\n' "$_log" >&2
    return 0
  fi
  echo "→ 呼叫者 $CALLER_PANE 處於危險 ($_reason)，觸發呼叫者脫離（Detached 卸載）..." >&2
  echo "  已卸載至背景，追蹤日誌 $_log" >&2
  # 以位置參數安全傳遞，避免空白與特殊字元注入
  # 使用 setsid + bash --noprofile --norc 確保獨立 session
  local _args=()
  for a in "${ORIG_ARGS[@]}"; do
    _args+=("$a")
  done
  # 避免重複加入 --internal-detached
  local _has_detached=false
  for a in "${_args[@]}"; do
    if [[ "$a" == "--internal-detached" ]]; then _has_detached=true; break; fi
  done
  if ! $_has_detached; then
    _args+=("--internal-detached")
  fi
  # 確保 workspace/cwd 正確傳遞（若原參數未指定則補上）
  # 使用 printf %q 安全轉義，或直接以 bash 陣列位置參數傳遞
  if command -v setsid >/dev/null 2>&1; then
    # 使用位置參數安全傳遞，子進程內部重定向至日誌，確保輸出被捕獲
    setsid bash --noprofile --norc -c 'exec >"$1" 2>&1; shift; exec "$1" "${@:2}"' _ "$_log" "$_SCRIPT_PATH" "${_args[@]}" < /dev/null &
  else
    # fallback: nohup
    nohup bash --noprofile --norc -c 'exec >"$1" 2>&1; shift; exec "$1" "${@:2}"' _ "$_log" "$_SCRIPT_PATH" "${_args[@]}" < /dev/null &
  fi
  echo "  Detached PID $! 日誌 $_log" >&2
  exit 0
}

# ---------- 通用 helpers ----------
run() {
  if $DRY_RUN; then
    printf '[dry-run] %s\n' "$*" >&2
  else
    echo "→ $*" >&2
    # 以 env -u 隔離 _INIT_WORKSPACE_DETACHED 避免洩漏至新創 pane
    eval "env -u _INIT_WORKSPACE_DETACHED $@" >/dev/null 2>&1 || {
      echo "警告: 執行失敗: $*" >&2
      return 1
    }
  fi
}

# 關閉指定 tab 下超出 desired 的 pane（含呼叫者脫離檢查）
ensure_tab_pane_count() {
  local tab_id="$1" desired="$2"
  # 呼叫者脫離檢查
  if is_caller_in_danger "$tab_id" "$desired"; then
    trigger_detached "tab $tab_id 收斂至 $desired 将關閉呼叫者"
  fi
  local panes
  panes="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
desired=int(sys.argv[2])
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in panes[desired:]:
    print(p['pane_id'])
except Exception: pass
" "$tab_id" "$desired" 2>/dev/null || true)"
  for pid in $panes; do
    if $DRY_RUN; then
      printf '[dry-run] %s pane close "%s"\n' "$HERDR_BIN" "$pid" >&2
    else
      echo "  關閉多餘 pane $pid (tab $tab_id)" >&2
      if ! env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane close "$pid" >/dev/null 2>&1; then
        echo "警告: pane close $pid 失敗，重試..." >&2
        sleep 0.3
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane close "$pid" >/dev/null 2>&1 || echo "警告: pane close $pid 重試仍失敗，繼續" >&2
      fi
    fi
  done
}

# 確保有 N 個 tab；回傳 tab ids 陣列
ensure_tabs() {
  local desired=3
  local tabs_json tab_count
  tabs_json="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null || echo '{"result":{"tabs":[]}}')"
  tab_count="$(printf '%s' "$tabs_json" | python3 -c "import json,sys; print(len(json.load(sys.stdin)['result']['tabs']))" 2>/dev/null || echo 0)"

  # 無論是否 --reset，多餘的 tab (超過 3 個) 皆應收斂，確保冪等與固定三 tab 佈局
  # 保留每個標記 ①,②,③ 各一個（number 最小的），其餘視為多餘關閉，避免 agent 跑到第三
  if [[ "$tab_count" -gt 3 ]]; then
    local extra
    extra="$(printf '%s' "$tabs_json" | python3 -c "
import json,sys
try:
  tabs=json.load(sys.stdin)['result']['tabs']
  keep=[]
  for marker in ['①', '②', '③']:
    cands=[t for t in tabs if marker in t.get('label','')]
    if cands:
      keep.append(min(cands, key=lambda t: t['number']))
  # 若 keep 已有 3 個，ordered 為 keep 依 ①,②,③ 排序，其餘為 extra
  # 若 keep 不足 3 個，補上其他 target 按原邏輯
  if len(keep)<3:
    def is_target(t):
      l=t.get('label','')
      return '①' in l or '②' in l or '③' in l or 'agents' in l.lower() or 'plugins' in l.lower()
    target=[t for t in tabs if is_target(t)]
    others=[t for t in tabs if t not in target]
    target_sorted=sorted(target, key=lambda t: (0 if '①' in t.get('label','') or 'agents' in t.get('label','').lower() else 1 if '②' in t.get('label','') else 2, t['number']))
    others_sorted=sorted(others, key=lambda t: t['number'])
    ordered=target_sorted+others_sorted
    # 避免重複：已 keep 的不再加入
    seen=set(k['tab_id'] for k in keep)
    for t in ordered:
      if t['tab_id'] not in seen:
        keep.append(t)
        if len(keep)>=3: break
    # 若仍不足，補 others
    if len(keep)<3:
      for t in others_sorted:
        if t['tab_id'] not in seen:
          keep.append(t)
          if len(keep)>=3: break
  # keep 為要保留的 3 個，其餘為 extra
  keep_ids=set(k['tab_id'] for k in keep[:3])
  for t in tabs:
    if t['tab_id'] not in keep_ids:
      print(t['tab_id'])
except Exception: pass
" 2>/dev/null || true)"
    for tid in $extra; do
      if is_caller_in_tab "$tid"; then
        if $DRY_RUN; then
          printf '[dry-run] 將卸載至背景: %s --internal-detached %s (原因: tab %s 關閉將影響呼叫者)\n' "$_SCRIPT_PATH" "${ORIG_ARGS[*]}" "$tid" >&2
        else
          trigger_detached "tab $tid 關閉將影響呼叫者"
        fi
      fi
      run "\"$HERDR_BIN\" tab close \"$tid\""
    done
    tabs_json="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null || echo '{"result":{"tabs":[]}}')"
    tab_count="$(printf '%s' "$tabs_json" | python3 -c "import json,sys; print(len(json.load(sys.stdin)['result']['tabs']))" 2>/dev/null || echo 0)"
  fi

  local _has_1 _has_2 _has_3
  _has_1="$(printf '%s' "$tabs_json" | python3 -c "import json,sys; print(any('①' in t.get('label','') for t in json.load(sys.stdin)['result']['tabs']))" 2>/dev/null || echo False)"
  _has_2="$(printf '%s' "$tabs_json" | python3 -c "import json,sys; print(any('②' in t.get('label','') for t in json.load(sys.stdin)['result']['tabs']))" 2>/dev/null || echo False)"
  _has_3="$(printf '%s' "$tabs_json" | python3 -c "import json,sys; print(any('③' in t.get('label','') for t in json.load(sys.stdin)['result']['tabs']))" 2>/dev/null || echo False)"
  while [[ "$_has_1" != "True" || "$_has_2" != "True" || "$_has_3" != "True" ]] && [[ "$tab_count" -lt 5 ]]; do
    if $DRY_RUN; then
      printf '[dry-run] %s tab create --workspace %s --cwd %s --no-focus (補齊缺失標記 tab)\n' "$HERDR_BIN" "$WORKSPACE" "$CWD" >&2
      tab_count=$((tab_count + 1))
      [[ "$_has_1" != "True" ]] && _has_1="True" && continue
      [[ "$_has_2" != "True" ]] && _has_2="True" && continue
      [[ "$_has_3" != "True" ]] && _has_3="True" && continue
    else
      local out new_tab_id
      out="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab create --workspace "$WORKSPACE" --cwd "$CWD" --no-focus 2>&1)" || { echo "警告: 建立 tab 失敗: $out" >&2; break; }
      tab_count=$((tab_count + 1))
      new_tab_id="$(printf '%s' "$out" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['tab']['tab_id'])" 2>/dev/null || true)"
      if [[ "$_has_1" != "True" ]]; then
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab rename "$new_tab_id" "① agents" >/dev/null 2>&1 || true
        _has_1="True"
        echo "  已重建缺失的 ① agents ($new_tab_id)" >&2
      elif [[ "$_has_2" != "True" ]]; then
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab rename "$new_tab_id" "② plugins+git" >/dev/null 2>&1 || true
        _has_2="True"
        echo "  已重建缺失的 ② plugins+git ($new_tab_id)" >&2
      elif [[ "$_has_3" != "True" ]]; then
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab rename "$new_tab_id" "③ shell" >/dev/null 2>&1 || true
        _has_3="True"
        echo "  已重建缺失的 ③ shell ($new_tab_id)" >&2
      fi
      tabs_json="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null || echo '{"result":{"tabs":[]}}')"
    fi
  done
  while [[ "$tab_count" -lt "$desired" ]]; do
    if $DRY_RUN; then
      printf '[dry-run] %s tab create --workspace %s --cwd %s --no-focus\n' "$HERDR_BIN" "$WORKSPACE" "$CWD" >&2
      tab_count=$((tab_count + 1))
    else
      local out
      out="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab create --workspace "$WORKSPACE" --cwd "$CWD" --no-focus 2>&1)" || {
        echo "警告: 建立 tab 失敗: $out" >&2; break; }
      tab_count=$((tab_count + 1))
      echo "  已建立 tab ($tab_count/$desired)" >&2
    fi
  done

  # 檢查並修正 tab 順序，確保 ①,②,③ 依 number 順序排列（避免刪加後 agent 跑到第三）
  local _order_ok
  _order_ok="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
try:
  tabs=json.load(sys.stdin)['result']['tabs']
  tabs_by_num=sorted(tabs, key=lambda t: t['number'])
  if len(tabs_by_num)>=3 and '①' in tabs_by_num[0].get('label','') and '②' in tabs_by_num[1].get('label','') and '③' in tabs_by_num[2].get('label',''):
    print('ok')
  else:
    print('bad')
except Exception: print('bad')
" 2>/dev/null || echo bad)"
  if [[ "$_order_ok" == "bad" ]]; then
    echo "  警告: Tab 順序錯誤 (非 ①→②→③)，重建以修正順序..." >&2
    if $DRY_RUN; then
      printf '[dry-run] 將重建 3 tabs 以修正順序: ① agents, ② plugins+git, ③ shell\n' >&2
    else
      # 建立臨時 tab 以保持 workspace 存活，避免關閉所有 tabs 導致 workspace 被刪除
      local _tmp_keep_json _tmp_keep_id
      _tmp_keep_json="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab create --workspace "$WORKSPACE" --cwd "$CWD" --no-focus 2>&1)" || true
      _tmp_keep_id="$(printf '%s' "$_tmp_keep_json" | python3 -c "import json,sys; print(json.load(sys.stdin).get('result',{}).get('tab',{}).get('tab_id',''))" 2>/dev/null || true)"
      # 收集所有 ①②③ tabs
      local _all_target_ids
      _all_target_ids="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
try:
  tabs=json.load(sys.stdin)['result']['tabs']
  for t in tabs:
    if '①' in t.get('label','') or '②' in t.get('label','') or '③' in t.get('label',''):
      print(t['tab_id'])
except Exception: pass
" 2>/dev/null || true)"
      for tid in $_all_target_ids; do
        # 跳過臨時 tab 本身
        if [[ "$tid" == "$_tmp_keep_id" ]]; then continue; fi
        if is_caller_in_tab "$tid"; then
          trigger_detached "修正 tab 順序需關閉呼叫者所在 tab $tid"
        fi
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab close "$tid" >/dev/null 2>&1 || true
      done
      sleep 0.5
      tabs_json="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null || echo '{"result":{"tabs":[]}}')"
      tab_count="$(printf '%s' "$tabs_json" | python3 -c "import json,sys; print(len(json.load(sys.stdin)['result']['tabs']))" 2>/dev/null || echo 0)"
      # 依正確順序重建 ①,②,③
      for _label in "① agents" "② plugins+git" "③ shell"; do
        local _out2 _new_id
        _out2="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab create --workspace "$WORKSPACE" --cwd "$CWD" --no-focus 2>&1)" || continue
        _new_id="$(printf '%s' "$_out2" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['tab']['tab_id'])" 2>/dev/null || true)"
        if [[ -n "$_new_id" ]]; then
          env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab rename "$_new_id" "$_label" >/dev/null 2>&1 || true
          echo "  已重建 $_label ($_new_id) 以修正順序" >&2
        fi
      done
      # 關閉臨時 tab
      if [[ -n "$_tmp_keep_id" ]]; then
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab close "$_tmp_keep_id" >/dev/null 2>&1 || true
      fi
      tabs_json="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null || echo '{"result":{"tabs":[]}}')"
    fi
  fi

  herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
try:
  tabs=json.load(sys.stdin)['result']['tabs']
  def is_target(t):
      l=t.get('label','')
      return '①' in l or '②' in l or '③' in l
  target=[t for t in tabs if is_target(t)]
  if len(target)>=3:
      def order_key(t):
          l=t.get('label','')
          if '①' in l: return 0
          if '②' in l: return 1
          if '③' in l: return 2
          return 3
      target=sorted(target, key=lambda t: (order_key(t), t['number']))
      for t in target[:3]:
          print(t['tab_id'])
      sys.exit(0)
  tabs_sorted=sorted(tabs, key=lambda t: t['number'])
  for t in tabs_sorted[:3]:
      print(t['tab_id'])
except Exception: pass
" 2>/dev/null || true
}

label_tab() {
  local tab_id="$1" label="$2"
  if $DRY_RUN; then
    printf '[dry-run] %s tab rename %s "%s"\n' "$HERDR_BIN" "$tab_id" "$label" >&2
  else
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab rename "$tab_id" "$label" >/dev/null 2>&1 || echo "警告: tab rename $tab_id 失敗" >&2
  fi
}

# 等待 pane 就緒，統一錯誤處理
wait_pane_ready() {
  local pane_id="$1"
  for _ in $(seq 1 15); do
    local status
    status="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid:
      print(p.get('agent_status',''))
      break
except Exception: pass
" "$pane_id" 2>/dev/null || true)"
    if [[ "$status" == "unknown" || "$status" == "idle" || "$status" == "done" || -z "$status" ]]; then
      return 0
    fi
    sleep 0.3
  done
  echo "警告: pane $pane_id 等待就緒逾時 (5s)，仍繼續" >&2
  return 0
}

# 確保 pane 回到 shell 提示符（退出可能仍在運行的 TUI）
# 用於 Tab2 重建時 TOP_LEFT 錨點可能仍跑著舊的 herdr-file-viewer / 其他 TUI，
# 若直接 pane run 會把指令送進 TUI 的 stdin 而非 shell，導致 view 沒有出來。
ensure_pane_shell_ready() {
  local pane_id="$1"
  local tries="${2:-4}"
  for _ in $(seq 1 "$tries"); do
    local content
    content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source visible --lines 10 2>/dev/null || true)"
    if echo "$content" | grep -qE "⚡|\\$ |# |root@"; then
      return 0
    fi
    # 已顯示 File Explorer 表示 TUI 已在運行，無需重置（重建時此為少見的「已正確」狀態，
    # 但重建為了冪等仍需重啟以確保 env 正確，故不提前返回；此檢查僅用於早退避免誤殺 shell）
    # 此處不做 File Explorer 快捷返回，統一走重置流程以確保新實例能以正確 env 啟動
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-keys "$pane_id" ctrl+c >/dev/null 2>&1 || true
    sleep 0.15
    content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source visible --lines 10 2>/dev/null || true)"
    if echo "$content" | grep -qE "⚡|\\$ |# |root@"; then
      return 0
    fi
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-text "$pane_id" "q" >/dev/null 2>&1 || true
    sleep 0.15
    content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source visible --lines 10 2>/dev/null || true)"
    if echo "$content" | grep -qE "⚡|\\$ |# |root@"; then
      return 0
    fi
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-keys "$pane_id" escape >/dev/null 2>&1 || true
    sleep 0.15
    content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source visible --lines 10 2>/dev/null || true)"
    if echo "$content" | grep -qE "⚡|\\$ |# |root@"; then
      return 0
    fi
  done
  env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-keys "$pane_id" enter >/dev/null 2>&1 || true
  sleep 0.2
  return 0
}

# 驗證 pane 是否呈現預期內容，帶輪詢
verify_pane_content() {
  local pane_id="$1" kind="$2" timeout_ms="${3:-3000}"
  local tries=$(( timeout_ms / 300 ))
  [[ "$tries" -lt 1 ]] && tries=1
  for _ in $(seq 1 "$tries"); do
    if pane_has_expected_content "$pane_id" "$kind"; then
      return 0
    fi
    sleep 0.3
  done
  return 1
}

start_agent() {
  local name="$1" kind="$2" pane_id="$3"
  shift 3
  local extra_args=("$@")

  # 檢查該 pane 是否已有 agent
  local has_agent
  has_agent="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid:
      print(p.get('agent',''))
      break
except Exception: pass
" "$pane_id" 2>/dev/null || true)"

  if [[ -n "$has_agent" ]]; then
    echo "  pane $pane_id 已有 agent ($has_agent)，跳過 $name/$kind" >&2
    return 0
  fi

  if herdr_json agent list 2>/dev/null | python3 -c "import json,sys; data=json.load(sys.stdin); sys.exit(0 if any(a.get('agent')==sys.argv[1] for a in data.get('result',{}).get('agents',[])) else 1)" "$name" 2>/dev/null; then
    echo "  agent 名稱 $name 已存在，跳過建立" >&2
    return 0
  fi

  if $DRY_RUN; then
    printf '[dry-run] %s agent start %s --kind %s --pane %s -- %s\n' "$HERDR_BIN" "$name" "$kind" "$pane_id" "${extra_args[*]}" >&2
  else
    # Detached 模式下跳過延後，直接啟動（呼叫者已脫離）
    if [[ "${_INIT_WORKSPACE_DETACHED:-}" == "1" || "$_INTERNAL_DETACHED" == "true" ]]; then
      wait_pane_ready "$pane_id"
      echo "  啟動 $name ($kind) 於 $pane_id ... (Detached 模式)" >&2
      if ! env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" agent start "$name" --kind "$kind" --pane "$pane_id" -- "${extra_args[@]}" 2>&1; then
        echo "警告: 啟動 $name 失敗" >&2
      fi
      return 0
    fi
    if [[ "${HERDR_PANE_ID:-}" == "$pane_id" ]]; then
      echo "  目標 pane $pane_id 正在執行此腳本，延後啟動 $name ..." >&2
      (
        for _i in $(seq 1 30); do
          sleep 0.5
          _st="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid:
      print(p.get('agent_status',''))
except Exception: pass
" "$pane_id" 2>/dev/null || echo "busy")"
          if [[ "$_st" == "unknown" ]]; then
            _content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source visible --lines 5 2>/dev/null || true)"
            if echo "$_content" | grep -qE "⚡|\\$ |# |root@"; then
              echo "  延後啟動 $name 於 $pane_id ..." >&2
              if env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" agent start "$name" --kind "$kind" --pane "$pane_id" -- "${extra_args[@]}" 2>&1; then
                break
              else
                echo "警告: 延後啟動 $name 失敗，重試中..." >&2
              fi
            fi
          fi
        done
      ) &
      echo "  已排程延後啟動 $name (等待 pane 空閒後)" >&2
      return 0
    fi
    wait_pane_ready "$pane_id"
    echo "  啟動 $name ($kind) 於 $pane_id ..." >&2
    if ! env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" agent start "$name" --kind "$kind" --pane "$pane_id" -- "${extra_args[@]}" 2>&1; then
      echo "警告: 啟動 $name 失敗 (pane 可能不是閒置 shell)，嘗試延後重試..." >&2
      (
        for _i in $(seq 1 20); do
          sleep 0.5
          _st="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid:
      print(p.get('agent_status',''))
except Exception: pass
" "$pane_id" 2>/dev/null || echo "busy")"
          if [[ "$_st" == "unknown" ]]; then
            _content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source visible --lines 5 2>/dev/null || true)"
            if echo "$_content" | grep -qE "⚡|\\$ |# |root@"; then
              env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" agent start "$name" --kind "$kind" --pane "$pane_id" -- "${extra_args[@]}" 2>&1 || echo "警告: 延後啟動 $name 仍失敗" >&2
              break
            fi
          fi
        done
      ) &
    fi
  fi
}

run_in_pane() {
  local pane_id="$1" cmd="$2"
  if $DRY_RUN; then
    printf '[dry-run] %s pane run %s "%s"\n' "$HERDR_BIN" "$pane_id" "$cmd" >&2
  else
    wait_pane_ready "$pane_id"
    echo "  在 $pane_id 執行: $cmd" >&2
    if ! env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane run "$pane_id" "$cmd" >/dev/null 2>&1; then
      echo "警告: pane run $pane_id 失敗，等待後重試..." >&2
      wait_pane_ready "$pane_id"
      sleep 0.3
      env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane run "$pane_id" "$cmd" >/dev/null 2>&1 || echo "警告: pane run $pane_id 重試仍失敗" >&2
    fi
  fi
}

plugin_available() {
  local pid="$1"
  herdr_json plugin list --json 2>/dev/null | python3 -c "
import json,sys
want=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['plugins']:
    if p['plugin_id']==want:
      sys.exit(0)
  sys.exit(1)
except Exception: sys.exit(1)
" "$pid" 2>/dev/null
}

open_plugin_pane() {
  local plugin="$1" entrypoint="$2" target_pane="$3" placement="${4:-split}" direction="${5:-right}"
  if ! plugin_available "$plugin"; then
    echo "警告: plugin $plugin 未安裝，跳過" >&2
    return 0
  fi
  if $DRY_RUN; then
    printf '[dry-run] %s plugin pane open --plugin %s --entrypoint %s --placement %s --target-pane %s --direction %s --no-focus\n' \
      "$HERDR_BIN" "$plugin" "$entrypoint" "$placement" "$target_pane" "$direction" >&2
  else
    echo "  開啟 plugin $plugin/$entrypoint 於 $target_pane 附近 ($placement/$direction) ..." >&2
    if ! env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" plugin pane open --plugin "$plugin" --entrypoint "$entrypoint" --placement "$placement" --target-pane "$target_pane" --direction "$direction" --no-focus >/dev/null 2>&1; then
      echo "  (target-pane 方式失敗，改用預設放置)" >&2
      env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" plugin pane open --plugin "$plugin" --entrypoint "$entrypoint" --placement "$placement" --no-focus >/dev/null 2>&1 || \
        echo "警告: 開啟 plugin $plugin 失敗" >&2
    fi
  fi
}

auto_open_openspec_tasks() {
  local pane_id="$1"
  local tasks_tab="${2:-4}"
  if [[ "$OPENSPEC_AUTO_OPEN" != "true" ]]; then
    echo "  (openspec 自動開啟已停用 --no-openspec-auto-open)" >&2
    return 0
  fi

  local ready=false
  for _ in $(seq 1 10); do
    local content
    content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source recent-unwrapped --lines 30 2>/dev/null || true)"
    if echo "$content" | grep -qE "No active changes|archived|active|proposal|specs"; then
      ready=true
      break
    fi
    sleep 0.3
  done
  if ! $ready; then
    echo "警告: openspec pane $pane_id 未在時限內載入，跳過自動開啟" >&2
    return 0
  fi

  local active_count=0
  if command -v openspec >/dev/null 2>&1; then
    active_count="$(openspec list --json 2>/dev/null | python3 -c "import json,sys; print(len(json.load(sys.stdin).get('changes',[])))" 2>/dev/null || echo 0)"
  fi

  if $DRY_RUN; then
    if [[ "$active_count" -gt 0 ]]; then
      printf '[dry-run] active=%s → %s pane send-text %s "j" && %s pane send-keys %s enter && %s pane send-text %s "%s" (auto-open first active tasks)\n' \
        "$active_count" "$HERDR_BIN" "$pane_id" "$HERDR_BIN" "$pane_id" "$HERDR_BIN" "$pane_id" "$tasks_tab" >&2
    else
      printf '[dry-run] active=%s → show archive/active list view (no auto-open); if collapsed send Space to expand archived\n' "$active_count" >&2
      printf '[dry-run] %s pane read %s --source recent-unwrapped | grep -q "▸ archived" && %s pane send-text %s " " (expand)\n' \
        "$HERDR_BIN" "$pane_id" "$HERDR_BIN" "$pane_id" >&2
    fi
    return 0
  fi

  if [[ "$active_count" -gt 0 ]]; then
    echo "  openspec: 有 $active_count 個 active change → 自動打開第一個 change 的 tasks (tab $tasks_tab)" >&2
    sleep 0.5
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-text "$pane_id" "j" >/dev/null 2>&1 || true
    sleep 0.3
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-keys "$pane_id" enter >/dev/null 2>&1 || true
    sleep 0.6
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-text "$pane_id" "$tasks_tab" >/dev/null 2>&1 || true
    echo "  已發送自動開啟按鍵至 $pane_id (active → tasks)" >&2
  else
    echo "  openspec: 無 active change (active=0) → 顯示 archive/active list view (不自動開 tasks)" >&2
    # 確保停在 list view：若當前在 detail，Esc 回 list；已在 list 則無作用
    env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-keys "$pane_id" escape >/dev/null 2>&1 || true
    sleep 0.3
    # 檢查並展開被收合的區段，使 archived/active 皆可見
    # 預設 archived 在啟動時為收合（▸），需送 Space 展開為 ▾
    local list_content
    list_content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source recent-unwrapped --lines 40 2>/dev/null || true)"
    # archived 收合 → 當前選取應在 archived header，送 Space 展開
    if echo "$list_content" | grep -q "▸ archived"; then
      echo "  archived 區段為收合 (▸)，送 Space 展開..." >&2
      env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-text "$pane_id" " " >/dev/null 2>&1 || true
      sleep 0.3
    fi
    # active 收合（少見，僅當使用者手動收合）→ 需移至 active header 再展開
    if echo "$list_content" | grep -q "▸ active"; then
      echo "  active 區段為收合 (▸)，嘗試展開..." >&2
      # 先回到頂部再展開：k 多次確保選取在最上方 header
      env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-text "$pane_id" "k" >/dev/null 2>&1 || true
      sleep 0.2
      env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-text "$pane_id" "k" >/dev/null 2>&1 || true
      sleep 0.2
      # 確認當前內容仍含 ▸ active 再送 Space
      local recheck
      recheck="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source recent-unwrapped --lines 40 2>/dev/null || true)"
      if echo "$recheck" | grep -q "▸ active"; then
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-text "$pane_id" " " >/dev/null 2>&1 || true
        sleep 0.3
      fi
    fi
    echo "  已停於 list view (active=0，顯示 archive/active)" >&2
  fi
}

pane_has_expected_content() {
  local pane_id="$1"
  local kind="$2"
  local content
  content="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane read "$pane_id" --source visible --lines 30 2>/dev/null || true)"
  case "$kind" in
    tree)
      echo "$content" | grep -q "File Explorer" && return 0
      echo "$content" | grep -q "Directory: select a file to view" && return 0
      if echo "$content" | grep -q "⚡"; then
        return 1
      fi
      ;;
    openspec)
      if echo "$content" | grep -q "proposal" && echo "$content" | grep -q "specs" && echo "$content" | grep -q "design"; then
        return 0
      fi
      echo "$content" | grep -q "No active changes" && return 0
      echo "$content" | grep -q "No changes match" && return 0
      if echo "$content" | grep -q "archived" && echo "$content" | grep -q "codeing-agent-devcontainer"; then
        return 0
      fi
      ;;
    git)
      echo "$content" | grep -q "Graph -" && return 0
      echo "$content" | grep -q "git-igitt" && return 0
      ;;
  esac
  return 1
}

# ---------- Tab2 原子化重建 ----------
rebuild_tab2() {
  local tab_id="$1"
  echo "== 步驟 2: TAB2 三個 panel (上左/上右/下) ==" >&2

  local TAB2_PANES TAB2_COUNT
  TAB2_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$tab_id" 2>/dev/null || true)"
  TAB2_COUNT="$(echo "$TAB2_PANES" | grep -c . || true)"
  TAB2_COUNT="${TAB2_COUNT//[^0-9]/}"
  [[ -z "$TAB2_COUNT" ]] && TAB2_COUNT=0

  # 危險檢查：待關閉集合
  if is_caller_in_danger "$tab_id" 1; then
    trigger_detached "TAB2 收斂至 1 將關閉呼叫者 pane"
  fi

  if $DRY_RUN; then
    echo "  [dry-run] 將在 TAB2 ($tab_id) 強制重建: 清空 → 下切(2:1) + 右切 → 3 pane" >&2
    # 模擬錨點覆蓋檢查
    local _dry_anchor
    _dry_anchor="$(echo "$TAB2_PANES" | head -n1)"
    if [[ -n "$_dry_anchor" ]] && is_anchor_in_danger "$_dry_anchor"; then
      printf '[dry-run] 將卸載至背景: %s --internal-detached %s (原因: 錨點 %s 將被內容覆蓋)\n' "$_SCRIPT_PATH" "${ORIG_ARGS[*]}" "$_dry_anchor" >&2
    fi
    printf '[dry-run] %s pane close (收斂至1) → pane split down 0.666 → pane split right 0.76 → 注入 tree/openspec/git\n' "$HERDR_BIN" >&2
    return 0
  fi

  if [[ "$TAB2_COUNT" -ne 1 ]]; then
    echo "  TAB2 目前 $TAB2_COUNT pane，強制重建為標準 3 pane..." >&2
  else
    echo "  TAB2 強制重建 (即便已有 3 pane 也重建)..." >&2
  fi

  # 收斂到 1（已做呼叫者檢查）
  ensure_tab_pane_count "$tab_id" 1
  sleep 0.3
  TAB2_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$tab_id" 2>/dev/null || true)"
  TAB2_COUNT=1
  if [[ -z "$TAB2_PANES" ]]; then
    echo "  TAB2 沒有可用 pane，嘗試新建..." >&2
    local NEW_JSON
    NEW_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane create --tab "$tab_id" --cwd "$CWD" 2>&1)" || NEW_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --tab "$tab_id" --cwd "$CWD" 2>&1)" || true
    TAB2_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$tab_id" 2>/dev/null || true)"
  fi
  local TOP_LEFT
  TOP_LEFT="$(echo "$TAB2_PANES" | head -n1)"
  if [[ -z "$TOP_LEFT" ]]; then
    echo "警告: TAB2 仍無法取得基準 pane，跳過 TAB2" >&2
    HAS_ERROR=true
    return 1
  fi
  echo "  以 $TOP_LEFT 為基準建立佈局..." >&2

  # 檢查錨點覆蓋危險（呼叫者為錨點且後續將被內容覆蓋）
  if is_anchor_in_danger "$TOP_LEFT"; then
    trigger_detached "錨點 $TOP_LEFT 將被內容覆蓋 (herdr-file-viewer/plugin)"
  fi

  # 1) 向下分割
  echo "  1) 分割下方 pane..." >&2
  local DOWN_JSON BOTTOM
  DOWN_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TOP_LEFT" --direction down --ratio 0.666 --cwd "$CWD" --no-focus 2>&1)" || {
    echo "警告: 分割下方 pane 失敗: $DOWN_JSON" >&2
    # 先檢查是否實際已建立 (避免盲目重試多建 pane)
    sleep 0.5
    local _cur_cnt
    _cur_cnt="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try: print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$tab_id" 2>/dev/null || echo 0)"
    if [[ "$_cur_cnt" -ge 2 ]]; then
      echo "  首次分割可能已生效 (目前 $_cur_cnt pane)，跳過重試" >&2
      BOTTOM="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  # 取最新的 pane (非 TOP_LEFT)
  for p in panes:
    if p['pane_id']!=sys.argv[2]: print(p['pane_id']); break
except Exception: pass
" "$tab_id" "$TOP_LEFT" 2>/dev/null || true)"
      DOWN_JSON="{\"result\":{\"pane\":{\"pane_id\":\"$BOTTOM\"}}}"
    else
      wait_pane_ready "$TOP_LEFT"
      DOWN_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TOP_LEFT" --direction down --ratio 0.666 --cwd "$CWD" --no-focus 2>&1)" || echo "警告: 重試分割下方 pane 仍失敗: $DOWN_JSON" >&2
    fi
  }
  BOTTOM="$(printf '%s' "$DOWN_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['pane']['pane_id'])" 2>/dev/null || true)"
  if [[ -n "$BOTTOM" ]]; then
    # 驗證新 pane 出現在 pane list
    local _found
    _found="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid: print('1'); sys.exit(0)
except Exception: pass
print('0')
" "$BOTTOM" 2>/dev/null || echo 0)"
    if [[ "$_found" != "1" ]]; then
      sleep 0.5
      local _verify_cnt
      _verify_cnt="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try: print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$tab_id" 2>/dev/null || echo 0)"
      if [[ "$_verify_cnt" -ge 2 ]]; then
        echo "  下方 pane 可能已建立但未及時顯示 (目前 $_verify_cnt pane)，跳過重試" >&2
        BOTTOM="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
top=sys.argv[2]
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in panes:
    if p['pane_id']!=top: print(p['pane_id']); break
except Exception: pass
" "$tab_id" "$TOP_LEFT" 2>/dev/null || echo "$BOTTOM")"
      else
        echo "警告: 下方 pane $BOTTOM 未出現在 pane list，重試..." >&2
        wait_pane_ready "$TOP_LEFT"
        DOWN_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TOP_LEFT" --direction down --ratio 0.666 --cwd "$CWD" --no-focus 2>&1)" || true
        BOTTOM="$(printf '%s' "$DOWN_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['pane']['pane_id'])" 2>/dev/null || echo "$BOTTOM")"
      fi
    fi
  fi
  echo "    下方 pane: $BOTTOM" >&2

  # 2) 向右分割
  echo "  2) 分割右上 pane..." >&2
  local RIGHT_JSON TOP_RIGHT
  RIGHT_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TOP_LEFT" --direction right --ratio 0.76 --cwd "$CWD" --no-focus 2>&1)" || {
    echo "警告: 分割右上 pane 失敗: $RIGHT_JSON" >&2
    sleep 0.5
    local _cur_cnt2
    _cur_cnt2="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try: print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$tab_id" 2>/dev/null || echo 0)"
    if [[ "$_cur_cnt2" -ge 3 ]]; then
      echo "  首次分割可能已生效 (目前 $_cur_cnt2 pane)，跳過重試" >&2
      TOP_RIGHT="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
top=sys.argv[2]
bot=sys.argv[3]
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in panes:
    if p['pane_id'] not in (top, bot): print(p['pane_id']); break
except Exception: pass
" "$tab_id" "$TOP_LEFT" "$BOTTOM" 2>/dev/null || true)"
      RIGHT_JSON="{\"result\":{\"pane\":{\"pane_id\":\"$TOP_RIGHT\"}}}"
    else
      wait_pane_ready "$TOP_LEFT"
      RIGHT_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TOP_LEFT" --direction right --ratio 0.76 --cwd "$CWD" --no-focus 2>&1)" || echo "警告: 重試分割右上 pane 仍失敗: $RIGHT_JSON" >&2
    fi
  }
  TOP_RIGHT="$(printf '%s' "$RIGHT_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['pane']['pane_id'])" 2>/dev/null || true)"
  if [[ -n "$TOP_RIGHT" ]]; then
    local _found2
    _found2="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid: print('1'); sys.exit(0)
except Exception: pass
print('0')
" "$TOP_RIGHT" 2>/dev/null || echo 0)"
    if [[ "$_found2" != "1" ]]; then
      sleep 0.5
      local _verify_cnt2
      _verify_cnt2="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try: print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$tab_id" 2>/dev/null || echo 0)"
      if [[ "$_verify_cnt2" -ge 3 ]]; then
        echo "  右上 pane 可能已建立但未及時顯示 (目前 $_verify_cnt2 pane)，跳過重試" >&2
        TOP_RIGHT="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
top=sys.argv[2]
bot=sys.argv[3]
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in panes:
    if p['pane_id'] not in (top, bot): print(p['pane_id']); break
except Exception: pass
" "$tab_id" "$TOP_LEFT" "$BOTTOM" 2>/dev/null || echo "$TOP_RIGHT")"
      else
        echo "警告: 右上 pane $TOP_RIGHT 未出現在 pane list，重試..." >&2
        wait_pane_ready "$TOP_LEFT"
        RIGHT_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TOP_LEFT" --direction right --ratio 0.76 --cwd "$CWD" --no-focus 2>&1)" || true
        TOP_RIGHT="$(printf '%s' "$RIGHT_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['pane']['pane_id'])" 2>/dev/null || echo "$TOP_RIGHT")"
      fi
    fi
  fi
  echo "    右上 pane: $TOP_RIGHT  左上: $TOP_LEFT  下方: $BOTTOM" >&2

  # 3) 注入內容
  echo "  3) 上左 ($TOP_LEFT) → tree view (herdr-file-viewer)" >&2
  if plugin_available herdr-file-viewer; then
    local FV_BIN=""
    local FV_ROOT
    FV_ROOT="$(herdr_json plugin list --json 2>/dev/null | python3 -c "
import json,sys
try:
  for p in json.load(sys.stdin)['result']['plugins']:
    if p['plugin_id']=='herdr-file-viewer':
      print(p['plugin_root']); break
except Exception: pass
" 2>/dev/null || true)"
    if [[ -n "$FV_ROOT" && -x "$FV_ROOT/target/release/herdr-file-viewer" ]]; then
      FV_BIN="$FV_ROOT/target/release/herdr-file-viewer"
    fi
    if [[ -n "$FV_BIN" ]]; then
      # 以 HERDR_PLUGIN_CONFIG_DIR 注入設定目錄，確保讀取 config.toml
      local FV_CONFIG_DIR
      FV_CONFIG_DIR="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" plugin config-dir herdr-file-viewer 2>/dev/null || echo "/opt/herdr/plugins/config/herdr-file-viewer")"
      if [[ -z "$FV_CONFIG_DIR" ]]; then
        FV_CONFIG_DIR="/opt/herdr/plugins/config/herdr-file-viewer"
      fi
      echo "  注入 HERDR_PLUGIN_CONFIG_DIR=$FV_CONFIG_DIR 啟動 $FV_BIN (讀取 config.toml: baseline/syntax)" >&2
      # 關鍵修復：TOP_LEFT 可能是重建前的倖存者，仍跑著舊的 herdr-file-viewer TUI。
      # 若直接 pane run，指令會送進 TUI 的 stdin 而非 shell，導致 view 沒出來。
      # 先確保回到 shell 提示符，再注入
      ensure_pane_shell_ready "$TOP_LEFT" 4
      run_in_pane "$TOP_LEFT" "HERDR_PLUGIN_CONFIG_DIR=\"$FV_CONFIG_DIR\" \"$FV_BIN\""
      sleep 0.5
      if ! verify_pane_content "$TOP_LEFT" tree 3000; then
        echo "  ⚠ tree view 未出現，重試 (先重置 pane)..." >&2
        ensure_pane_shell_ready "$TOP_LEFT" 4
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane send-keys "$TOP_LEFT" enter >/dev/null 2>&1 || true
        sleep 0.2
        run_in_pane "$TOP_LEFT" "HERDR_PLUGIN_CONFIG_DIR=\"$FV_CONFIG_DIR\" \"$FV_BIN\""
        sleep 0.5
        if ! verify_pane_content "$TOP_LEFT" tree 2000; then
          echo "警告: tree view 仍未出現 (pane $TOP_LEFT 保持 shell)" >&2
          HAS_ERROR=true
        else
          echo "  重試後 tree view 已出現" >&2
        fi
      fi
    else
      open_plugin_pane herdr-file-viewer file-viewer "$TOP_LEFT" split right
      sleep 0.5
      # 基於實際 pane list 數量而非固定閾值處理多餘 pane
      local NEW_COUNT
      NEW_COUNT="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try: print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$tab_id" 2>/dev/null || echo 0)"
      if [[ "$NEW_COUNT" -gt 3 ]]; then
        echo "警告: plugin 另開了新 pane，實際數量 $NEW_COUNT >3，關閉多餘空 pane $TOP_LEFT" >&2
        env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane close "$TOP_LEFT" >/dev/null 2>&1 || true
        TOP_LEFT="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab and 'Files' in p.get('label','')+p.get('terminal_title',''):
      print(p['pane_id']); break
except Exception: pass
" "$tab_id" 2>/dev/null || echo "$TOP_LEFT")"
      fi
    fi
  else
    echo "  herdr-file-viewer 不可用，保持 shell" >&2
  fi

  echo "  4) 上右 ($TOP_RIGHT) → openspec" >&2
  if plugin_available herdr-openspec; then
    local OS_ROOT
    OS_ROOT="$(herdr_json plugin list --json 2>/dev/null | python3 -c "
import json,sys
try:
  for p in json.load(sys.stdin)['result']['plugins']:
    if p['plugin_id']=='herdr-openspec':
      print(p['plugin_root']); break
except Exception: pass
" 2>/dev/null || true)"
    if [[ -n "$OS_ROOT" && -x "$OS_ROOT/target/release/herdr-openspec" ]] && ! $DRY_RUN; then
      run_in_pane "$TOP_RIGHT" "$OS_ROOT/target/release/herdr-openspec ui"
      sleep 0.8
      auto_open_openspec_tasks "$TOP_RIGHT" "$OPENSPEC_TASKS_TAB"
    else
      open_plugin_pane herdr-openspec dashboard "$TOP_RIGHT" split right
      sleep 0.8
      local _actual_openspec_pane
      _actual_openspec_pane="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  candidates=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in candidates:
    if 'openspec' in p.get('label','').lower() or 'OpenSpec' in p.get('terminal_title',''):
      print(p['pane_id']); break
  else:
    print(sys.argv[2] if len(sys.argv)>2 else '')
except Exception: pass
" "$tab_id" "$TOP_RIGHT" 2>/dev/null || echo "$TOP_RIGHT")"
      if [[ -n "$_actual_openspec_pane" ]]; then
        auto_open_openspec_tasks "$_actual_openspec_pane" "$OPENSPEC_TASKS_TAB"
      fi
    fi
  else
    echo "  herdr-openspec 不可用，保持 shell" >&2
  fi

  echo "  5) 下方 ($BOTTOM) → git-igitt" >&2
  local GIT_CMD=""
  for cand in git-igitt git-igtii git-graph; do
    if command -v "$cand" >/dev/null 2>&1; then GIT_CMD="$cand"; break; fi
  done
  if [[ -z "$GIT_CMD" ]]; then GIT_CMD="git-igitt"; fi
  for _i in 1 2 3; do
    if herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | grep -q "$BOTTOM"; then break; fi
    sleep 0.3
  done
  # 檢查 git 指令是否存在
  if command -v "$GIT_CMD" >/dev/null 2>&1; then
    run_in_pane "$BOTTOM" "$GIT_CMD"
    sleep 0.5
    if ! verify_pane_content "$BOTTOM" git 2000; then
      echo "  ⚠ git view 未出現，重試..." >&2
      ensure_pane_shell_ready "$BOTTOM" 2
      run_in_pane "$BOTTOM" "$GIT_CMD"
      sleep 0.5
    fi
  else
    echo "警告: $GIT_CMD 不可用，保持 shell" >&2
  fi

  # 重新命名
  env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane rename "$TOP_LEFT" "tree"  >/dev/null 2>&1 || true
  env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane rename "$TOP_RIGHT" "openspec" >/dev/null 2>&1 || true
  env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane rename "$BOTTOM" "git" >/dev/null 2>&1 || true

  # 檢查多餘 pane
  local FINAL_COUNT
  FINAL_COUNT="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try: print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$tab_id" 2>/dev/null || echo 0)"
  if [[ "$FINAL_COUNT" -gt 3 ]]; then
    echo "警告: TAB2 最終數量 $FINAL_COUNT >3，基於實際數量關閉多餘 pane" >&2
    ensure_tab_pane_count "$tab_id" 3
  elif [[ "$FINAL_COUNT" -lt 3 ]]; then
    echo "警告: TAB2 最終數量 $FINAL_COUNT <3，未完整復原" >&2
    HAS_ERROR=true
  fi
}

main() {
  # 偵測呼叫者
  detect_caller_pane

  # 鎖
  if ! $DRY_RUN; then
    if ! acquire_lock; then
      echo "錯誤: 無法取得鎖 (等待 10s 逾時)，請稍後重試" >&2
      exit 1
    fi
  fi
  
  echo "→ 目標 workspace: $WORKSPACE (caller=$CALLER_PANE) (cwd=$CWD) reset=$RESET dry-run=$DRY_RUN" >&2
  if [[ -n "${_INIT_WORKSPACE_DETACHED:-}" ]]; then
    echo "  (Detached 模式: _INIT_WORKSPACE_DETACHED=1，已脫離呼叫者)" >&2
  fi

  # 解析 tab 列表
  echo "== 步驟 0: 確保 3 個 tab ==" >&2
  local TABS=()
  mapfile -t TABS < <(ensure_tabs)
  if [[ ${#TABS[@]} -lt 3 ]]; then
    if $DRY_RUN; then
      echo "  [dry-run] 目前只有 ${#TABS[@]} 個 tab，模擬補齊至 3 個" >&2
      while [[ ${#TABS[@]} -lt 3 ]]; do
        TABS+=("w1:tX-dryrun-${#TABS[@]}")
      done
    else
      echo "警告: 無法建立 3 個 tab (目前 ${#TABS[@]})，未完整復原" >&2
      HAS_ERROR=true
    fi
  fi
  local TAB1="${TABS[0]}"
  local TAB2="${TABS[1]}"
  local TAB3="${TABS[2]}"
  echo "  TAB1=$TAB1  TAB2=$TAB2  TAB3=$TAB3" >&2

  label_tab "$TAB1" "① agents"
  label_tab "$TAB2" "② plugins+git"
  label_tab "$TAB3" "③ shell"

  # ---- TAB1: 左右兩個 agent ----
  echo "== 步驟 1: TAB1 左右兩個 agent ==" >&2
  local TAB1_PANES TAB1_PANE_COUNT
  TAB1_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in panes: print(p['pane_id'])
except Exception: pass
" "$TAB1" 2>/dev/null || true)"
  TAB1_PANE_COUNT="$(echo "$TAB1_PANES" | grep -c . || true)"
  TAB1_PANE_COUNT="${TAB1_PANE_COUNT//[^0-9]/}"
  [[ -z "$TAB1_PANE_COUNT" ]] && TAB1_PANE_COUNT=0

  # RESET 模式下多餘 pane 收斂（納入呼叫者脫離檢查）
  if $RESET && [[ "$TAB1_PANE_COUNT" -gt 1 ]]; then
    if is_caller_in_danger "$TAB1" 1; then
      trigger_detached "TAB1 RESET 收斂將關閉呼叫者"
    fi
    ensure_tab_pane_count "$TAB1" 1
    TAB1_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$TAB1" 2>/dev/null || true)"
    TAB1_PANE_COUNT=1
  elif [[ "$TAB1_PANE_COUNT" -gt 2 ]]; then
    # 無論是否 RESET，多餘 pane 皆收斂（呼叫者保護）
    if is_caller_in_danger "$TAB1" 2; then
      trigger_detached "TAB1 多餘 pane 收斂將關閉呼叫者"
    fi
    ensure_tab_pane_count "$TAB1" 2
    TAB1_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$TAB1" 2>/dev/null || true)"
    TAB1_PANE_COUNT="$(echo "$TAB1_PANES" | grep -c . || true)"
    TAB1_PANE_COUNT="${TAB1_PANE_COUNT//[^0-9]/}"
  fi

  local TAB1_LEFT TAB1_RIGHT
  TAB1_LEFT="$(echo "$TAB1_PANES" | head -n1)"
  if [[ -z "$TAB1_LEFT" ]]; then
    echo "警告: TAB1 沒有 pane，未完整復原" >&2
    HAS_ERROR=true
  else
    if [[ "$TAB1_PANE_COUNT" -eq 1 ]]; then
      echo "  TAB1 只有 1 pane，分割出右側 pane..." >&2
      if $DRY_RUN; then
        printf '[dry-run] %s pane split --pane %s --direction right --cwd %s --no-focus\n' "$HERDR_BIN" "$TAB1_LEFT" "$CWD" >&2
        TAB1_RIGHT="w1:pX(dry-run)"
      else
        if is_anchor_in_danger "$TAB1_LEFT"; then
          # 雖然分割不會覆蓋錨點內容，但右 pane 重建可能涉及關閉，保持檢查
          :
        fi
        local NEW_JSON
        NEW_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TAB1_LEFT" --direction right --ratio 0.666 --cwd "$CWD" --no-focus 2>&1)" || {
          echo "警告: 分割 TAB1 失敗: $NEW_JSON" >&2
          sleep 0.5
          local _tab1_cnt
          _tab1_cnt="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try: print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))
except Exception: print(0)
" "$TAB1" 2>/dev/null || echo 0)"
          if [[ "$_tab1_cnt" -ge 2 ]]; then
            echo "  TAB1 分割可能已生效 (目前 $_tab1_cnt pane)，跳過重試" >&2
            TAB1_RIGHT="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
left=sys.argv[2]
try:
  panes=[p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]
  for p in panes:
    if p['pane_id']!=left: print(p['pane_id']); break
except Exception: pass
" "$TAB1" "$TAB1_LEFT" 2>/dev/null || true)"
            NEW_JSON="{\"result\":{\"pane\":{\"pane_id\":\"$TAB1_RIGHT\"}}}"
          else
            wait_pane_ready "$TAB1_LEFT"
            NEW_JSON="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TAB1_LEFT" --direction right --ratio 0.666 --cwd "$CWD" --no-focus 2>&1)" || echo "警告: 重試分割 TAB1 仍失敗: $NEW_JSON" >&2
          fi
        }
        TAB1_RIGHT="$(printf '%s' "$NEW_JSON" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['pane']['pane_id'])" 2>/dev/null || true)"
        if [[ -n "$TAB1_RIGHT" ]]; then
          local _found
          _found="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
pid=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['pane_id']==pid: print('1'); sys.exit(0)
except Exception: pass
print('0')
" "$TAB1_RIGHT" 2>/dev/null || echo 0)"
          if [[ "$_found" != "1" ]]; then
            echo "警告: TAB1 右 pane $TAB1_RIGHT 未出現在 pane list" >&2
          fi
        fi
        echo "  新 pane: $TAB1_RIGHT" >&2
      fi
    else
      TAB1_RIGHT="$(echo "$TAB1_PANES" | sed -n '2p')"
      echo "  TAB1 已有 2 pane: $TAB1_LEFT (左) $TAB1_RIGHT (右)" >&2
      if ! $DRY_RUN; then
        local _cur_ratio
        _cur_ratio="$(herdr_json api snapshot 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  d=json.load(sys.stdin)['result']['snapshot']['layouts']
  for l in d:
    if l['tab_id']==tab and l['splits']:
      print(l['splits'][0]['ratio'])
      break
except Exception: pass
" "$TAB1" 2>/dev/null || echo "")"
        if [[ -n "$_cur_ratio" ]]; then
          if ! python3 -c "import sys; r=float(sys.argv[1]); sys.exit(0 if 0.61 <= r <= 0.71 else 1)" "$_cur_ratio" 2>/dev/null; then
            echo "  ⚠ TAB1 比例為 $_cur_ratio (期望 0.666 2:1)，自動修正中..." >&2
            if is_caller_in_danger "$TAB1" 1 || [[ "$CALLER_PANE" == "$TAB1_RIGHT" ]]; then
              trigger_detached "TAB1 比例修正將關閉呼叫者 $CALLER_PANE"
            fi
            if is_anchor_in_danger "$TAB1_LEFT"; then
              trigger_detached "TAB1 比例修正錨點 $TAB1_LEFT 將被覆蓋"
            fi
            env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane close "$TAB1_RIGHT" >/dev/null 2>&1 || echo "警告: 關閉 TAB1 右 pane 失敗" >&2
            sleep 0.3
            local _new_json
            _new_json="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane split --pane "$TAB1_LEFT" --direction right --ratio 0.666 --cwd "$CWD" --no-focus 2>&1)" || echo "警告: 重建 TAB1 失敗: $_new_json" >&2
            TAB1_RIGHT="$(printf '%s' "$_new_json" | python3 -c "import json,sys; print(json.load(sys.stdin)['result']['pane']['pane_id'])" 2>/dev/null || echo "$TAB1_RIGHT")"
            echo "  已重建右 pane: $TAB1_RIGHT (2:1)" >&2
            sleep 0.3
          else
            echo "  TAB1 比例正確 ($_cur_ratio)" >&2
          fi
        else
          echo "  (api snapshot 無 ratio 欄位，跳過比例檢查，僅保證數量)" >&2
        fi
      fi
    fi
    if [[ -n "$TAB1_LEFT" && -n "$TAB1_RIGHT" ]]; then
      start_agent "opencode-left" "opencode" "$TAB1_LEFT" --auto
      start_agent "codex-right"  "codex"    "$TAB1_RIGHT" --dangerously-bypass-approvals-and-sandbox
    fi
  fi

  # ---- TAB2 ----
  rebuild_tab2 "$TAB2"

  # ---- TAB3: 普通 shell ----
  echo "== 步驟 3: TAB3 普通 shell ==" >&2
  local TAB3_PANES TAB3_COUNT
  TAB3_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$TAB3" 2>/dev/null || true)"
  TAB3_COUNT="$(echo "$TAB3_PANES" | grep -c . || true)"
  TAB3_COUNT="${TAB3_COUNT//[^0-9]/}"
  [[ -z "$TAB3_COUNT" ]] && TAB3_COUNT=0
  # 修正：改為正確基於 TAB3_PANES 計算（而非 TAB2_PANES）
  # 無條件收斂：若數量 !=1 則收斂（無論是否 --reset）
  if [[ "$TAB3_COUNT" != "1" ]]; then
    echo "  TAB3 目前 $TAB3_COUNT pane，收斂至 1..." >&2
    if is_caller_in_danger "$TAB3" 1; then
      trigger_detached "TAB3 收斂將關閉呼叫者"
    fi
    ensure_tab_pane_count "$TAB3" 1
    TAB3_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$TAB3" 2>/dev/null || true)"
    TAB3_COUNT="$(echo "$TAB3_PANES" | grep -c . || true)"
    TAB3_COUNT="${TAB3_COUNT//[^0-9]/}"
    [[ -z "$TAB3_COUNT" ]] && TAB3_COUNT=0
    if [[ "$TAB3_COUNT" == "0" ]]; then
      echo "  TAB3 為 0 pane，嘗試新建..." >&2
      if $DRY_RUN; then
        printf '[dry-run] %s tab create --workspace %s --cwd %s --no-focus + pane move (修復 0 pane)\n' "$HERDR_BIN" "$WORKSPACE" "$CWD" >&2
        TAB3_PANES="w1:pX(dry-run)"
      else
        local _tmp_tab_json _tmp_pane_id _tmp_tab_id
        _tmp_tab_json="$(env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab create --workspace "$WORKSPACE" --cwd "$CWD" --no-focus 2>&1)" || echo "警告: 建立 TAB3 臨時 tab 失敗: $_tmp_tab_json" >&2
        _tmp_pane_id="$(printf '%s' "$_tmp_tab_json" | python3 -c "import json,sys; print(json.load(sys.stdin).get('result',{}).get('root_pane',{}).get('pane_id',''))" 2>/dev/null || true)"
        _tmp_tab_id="$(printf '%s' "$_tmp_tab_json" | python3 -c "import json,sys; print(json.load(sys.stdin).get('result',{}).get('tab',{}).get('tab_id',''))" 2>/dev/null || true)"
        if [[ -n "$_tmp_pane_id" ]]; then
          env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane move "$_tmp_pane_id" --tab "$TAB3" >/dev/null 2>&1 || echo "警告: 移動 pane 至 TAB3 失敗" >&2
          # 清理臨時 tab (若已空)
          if [[ -n "$_tmp_tab_id" ]]; then
            env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" tab close "$_tmp_tab_id" >/dev/null 2>&1 || true
          fi
        else
          echo "警告: 無法取得臨時 pane ID" >&2
        fi
        TAB3_PANES="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
tab=sys.argv[1]
try:
  for p in json.load(sys.stdin)['result']['panes']:
    if p['tab_id']==tab: print(p['pane_id'])
except Exception: pass
" "$TAB3" 2>/dev/null || true)"
      fi
    fi
  else
    echo "  TAB3 已有 1 pane: $TAB3_PANES" >&2
  fi
  for pid in $TAB3_PANES; do
    if $DRY_RUN; then
      printf '[dry-run] %s pane rename %s "shell"\n' "$HERDR_BIN" "$pid" >&2
    else
      env -u _INIT_WORKSPACE_DETACHED "$HERDR_BIN" pane rename "$pid" "shell" >/dev/null 2>&1 || echo "警告: pane rename $pid 失敗" >&2
    fi
  done

  echo "" >&2
  # 檢查關鍵佈局是否完整
  local _final_tab_count _final_t1 _final_t2 _final_t3
  if ! $DRY_RUN; then
    _final_tab_count="$(herdr_json tab list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "import json,sys; print(len(json.load(sys.stdin)['result']['tabs']))" 2>/dev/null || echo 0)"
    _final_t1="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "import json,sys; tab=sys.argv[1]; print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))" "$TAB1" 2>/dev/null || echo 0)"
    _final_t2="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "import json,sys; tab=sys.argv[1]; print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))" "$TAB2" 2>/dev/null || echo 0)"
    _final_t3="$(herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "import json,sys; tab=sys.argv[1]; print(len([p for p in json.load(sys.stdin)['result']['panes'] if p['tab_id']==tab]))" "$TAB3" 2>/dev/null || echo 0)"
    if [[ "$_final_tab_count" -lt 3 || "$_final_t1" != "2" || "$_final_t2" != "3" || "$_final_t3" != "1" ]]; then
      echo "警告: 未完整復原 — tabs=$_final_tab_count T1=$_final_t1 T2=$_final_t2 T3=$_final_t3 (期望 3/2/3/1)" >&2
      HAS_ERROR=true
    fi
  fi

  if $HAS_ERROR; then
    echo "⚠ 未完整復原，請檢查日誌與快照" >&2
  else
    echo "✅ 完成! 佈局:" >&2
  fi
  echo "   TAB1 ($TAB1):  [opencode --auto | codex --dangerously-bypass-approvals-and-sandbox]" >&2
  echo "   TAB2 ($TAB2):  [tree (file-viewer) | openspec]" >&2
  echo "                  [git-igitt (下方)]" >&2
  echo "   TAB3 ($TAB3):  [shell]" >&2
  if ! $DRY_RUN; then
    echo "" >&2
    echo "目標 workspace: $WORKSPACE (caller=$CALLER_PANE) 快照:" >&2
    herdr_json pane list --workspace "$WORKSPACE" 2>/dev/null | python3 -c "
import json,sys
try:
  data=json.load(sys.stdin)
  for p in data['result']['panes']:
    print(f\"  {p['pane_id']} tab={p['tab_id']} label={p.get('label','')} cwd={p.get('cwd','')} status={p.get('agent_status','')}\")
except Exception as e: print(e)
" 2>&1 | head -n 20 >&2 || true
    echo "" >&2
    herdr_json api snapshot 2>/dev/null | python3 -c "
import json,sys
try:
  d=json.load(sys.stdin)['result']['snapshot']['layouts']
  for l in d:
    print(f\"  {l['tab_id']} splits={l.get('splits',[])}\")
except Exception: print('  (無 snapshot)')
" 2>&1 | head -n 20 >&2 || true
  else
    echo "" >&2
    echo "[dry-run] 目標 workspace: $WORKSPACE (caller=$CALLER_PANE) 預覽完成，無實際修改" >&2
  fi

  release_lock
  if $HAS_ERROR; then
    return 1
  fi
}

main "$@"
