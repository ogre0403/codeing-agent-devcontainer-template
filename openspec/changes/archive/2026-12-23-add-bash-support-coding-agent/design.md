# Design

## Context

目前 `scripts/coding-agent.zsh` 包含大量 zsh 專有語法（見 proposal），無法在 bash 下執行。`scripts/install-coding-agent.sh` 寫死 `target="${ZDOTDIR:-$HOME}/.zshrc"` 並固定注入 `coding-agent.zsh`。專案語言為 zh-TW，需支援 bash 3.2+（含 macOS 預設）與 zsh 5.9+，並保持容器啟動邏輯（docker run、掛載、就緒探測、`--via` 輸出）完全一致。

## Goals / Non-Goals

**Goals:**
- 提供 bash 與 zsh 雙版本 `coding-agent` 函式，行為與輸出完全等價
- 讓 `install-coding-agent.sh` 自動判斷當前 shell，零參數即可正確安裝
- 保持向後相容：既有 zsh 使用者無需變更操作

**Non-Goals:**
- 合併為單一 polyglot 檔案（可讀性與維護成本過高）
- 支援 fish / csh / 其他 shell
- 改變容器啟動的核心邏輯（`herdr-remote-entrypoint`、`tini`、XDG volumes 等）

## Decisions

### Decision: 採用雙檔案並列，而非單一相容層

**選擇：** 新增 `scripts/coding-agent.bash` 與 `scripts/devcontainer-aliases.bash`，保留原 `*.zsh` 不動。

**理由：**
- 兩 shell 陣列索引、參數展開、字串處理差異大，polyfill 會使程式碼難讀且易錯
- 雙檔案可獨立測試（`bash -n` / `zsh -n`），驗證等價性更直觀
- 未來修改時可保持兩版本同步 diff

**替代方案：** 單一 `coding-agent.sh` 以 `if [ -n "$ZSH_VERSION" ]` 分支 — 否決，因每個語法點都要分支，維護負擔重。

### Decision: Bash 語法對照表

| zsh | bash 等價 | 備註 |
|-----|----------|------|
| `${PWD:t}` / `${var:t}` | `${var##*/}` / `$(basename -- "$var")` | basename 語意一致 |
| `${var:l}` | `printf '%s' "$var" \| tr '[:upper:]' '[:lower:]'` | 一律用 `tr`，相容 bash 3.2，不使用 `${var,,}` |
| `${2:A}` | `realpath -m -- "$2"` 或 `readlink -f` 或 `cd+pwd` fallback 函式 `abs_path()` | 按可用性降級 |
| `${(q)tok}` / `${(qq)via_cmd}` | `printf '%q ' "${via_tokens[@]}"` 或手動轉義 | bash `printf %q` 為對應功能 |
| `print -u2 msg` | `printf '%s\n' "msg" >&2` |  |
| `print -r -- msg` | `printf '%s\n' "msg"` |  |
| `${var[1,32]}` | `${var:0:32}` |  |
| `${arr[1]}` / `${arr[2,-1]}` | `${arr[0]}` / `"${arr[@]:1}"` | 索引差異 |
| `[[ $var =~ '^t[0-9]+$' ]]` | `[[ $var =~ ^t[0-9]+$ ]]` | bash 正則不可加引號 |
| `while (( $# > 0 ))` | `while (( $# > 0 ))` 或 `while [ $# -gt 0 ]` | bash 亦支援前者 |

**理由：** 一律採用 bash 3.2 相容語法，確保在 macOS 預設 bash 下亦可正常執行；選擇最貼近原語意的 bash 寫法，確保推導結果位元一致。

### Decision: 安裝腳本自動判斷策略

**術語定義：** 本文件所稱「當前 shell」指「安裝後將載入 rc 檔的互動式 shell」，而非執行 `install-coding-agent.sh` 的 `#!/bin/sh` 程序本身。由於安裝腳本以獨立 POSIX sh 程序執行，無法直接繼承呼叫者的 `$BASH_VERSION`/`$ZSH_VERSION`，因此自動判斷本質為 best-effort，需配合明確的失敗處理。

**判斷優先順序：**
1. 顯式 `--shell bash|zsh|auto` → 直接採用；其中 `bash`/`zsh` 為指定 shell，`auto` 為觸發自動偵測；`--shell` 優先於環境變數與預設偵測
2. 環境變數 `CODING_AGENT_SHELL=bash|zsh`（可選，供 CI 明確指定，優於自動偵測；僅接受 `bash`/`zsh`，`auto` 或其他值視為非法，報錯退出）
3. 自動偵測（`--shell auto` 或無參數且無環境變數時）：
   - 優先檢查父進程鏈：`ps -o comm= -p $PPID` 向上遞迴追溯至多 3 層，取距離 installer 最近（PPID 最優先）的可識別 shell；若同時出現 bash 與 zsh 祖先，以最近者為準
   - 若父進程鏈無結論，再檢查 `basename -- "$SHELL"`（登入 shell）是否為 `bash` / `zsh`
   - 兩者皆無結論 → 判定為「無法判斷」，以非零退出並提示 `Unable to detect shell. Please specify --shell bash|zsh`，不修改任何檔案
   - 衝突情境（父進程為 bash 但 `$SHELL` 為 zsh）：以父進程為準，因安裝腳本通常由當前互動式 shell 觸發，父進程更貼近「將載入 rc 的 shell」

**預設 target 對照：**
- bash → `$HOME/.bashrc`（bash 無 `ZDOTDIR` 標準，一律使用 `$HOME`）
- zsh  → `${ZDOTDIR:-$HOME}/.zshrc`

**`--file` 與 `--shell` 互動規則：**
- `--file /custom/path` 單獨使用但偵測失敗 → 報錯要求補 `--shell`
- `--file /custom/path --shell bash` → 寫入 `/custom/path` 但內容為 bash 版
- `--shell auto --file /custom/path` → 先執行自動偵測決定內容，再寫入指定路徑
- `CODING_AGENT_SHELL` 與 `--shell` 同時存在時，`--shell` 優先

**Marker 策略：**
- 兩 shell 共用同一對 marker：`# >>> codeing-agent-devcontainer: coding-agent >>>` / `<<<`
- 安裝時 AWK 移除所有舊 marker 區塊（無論先前為 bash 或 zsh 內容），再寫入新 shell 對應內容，確保同一檔案內僅保留單一區塊，無跨污染或重複
- 若使用者先裝 zsh 版後改裝 bash 版至同一檔案，舊 zsh 區塊 SHALL 被覆蓋為 bash 區塊

**理由：** 將不可靠的啟發式判斷改為「可信時採用、不可信時報錯」，避免靜默寫錯檔案；`--file` 與 `--shell` 正交化，使自訂路徑不產生歧義。

### Decision: Devcontainer aliases 處理

現有 `devcontainer-aliases.zsh` 經檢查已為 POSIX 相容（僅 alias + function + docker run），可直接複製為 `devcontainer-aliases.bash`，兩檔案內容保持一致，僅副檔名區分，安裝腳本依 shell 選擇對應檔案。

**替代方案：** 共用單一 `devcontainer-aliases.sh` — 可行但為保持與 `coding-agent.*` 命名一致，選擇雙檔案。

## Risks / Trade-offs

- [風險] 雙檔案同步漂移 → 緩解：新增 `scripts/check-sync.sh` 或在 CI 中以 mock docker 攔截兩版本產生的 `docker run` argv 進行 snapshot 比對
- [風險] `realpath`/`readlink -f` 在不同 OS 表現不一致 → 緩解：實作 fallback 函式 `abs_path()`，依序嘗試 `realpath -m`、`readlink -f`、`cd+pwd`
- [風險] 自動判斷在獨立程序中不可靠 → 緩解：改為 best-effort + 明確報錯，不提供靜默 fallback；安裝提示明確顯示 `Installed [bash|zsh] in <path>`
- [風險] 安裝後 rc 在目標 shell 無法載入（注入內容含 shell 專有語法） → 緩解：測試中僅抽取 marker 區塊至暫存檔（避免執行使用者 rc 中其他命令），再以 `bash -n`/`bash -c 'source <extracted>'` 與 `zsh -n`/`zsh -c 'source <extracted>'` 驗證可解析與載入；共用 marker 覆蓋策略確保無跨污染
- [風險] `--via` quoting 在兩 shell 表現不同但皆可執行 → 緩解：等價性驗證區分「使用者可見行為一致」（容器參數、掛載、錯誤訊息）與「允許差異」（`--via` quoting 只要能被 `sh -c` 正確還原即視為等價）
- [風險] Mock 測試需涵蓋完整啟動流程 → 緩解：mock `docker` 需回應 `run`（記錄 argv）、`inspect`（回 `true`）、`exec hc server status`（回含 `pid`/`version` 的 JSON）、`network connect`（成功）、`logs`/`rm`（空），並 mock `sleep`/`date` 以避免 20 秒真實等待
- [Trade-off] 雙檔案增加維護量 vs 單檔複雜度 → 選擇可維護性優先，透過文件與測試降低同步成本

## Migration Plan

1. 新增 `coding-agent.bash` 與 `devcontainer-aliases.bash`（不影響既有 zsh 使用者）
2. 修改 `install-coding-agent.sh` 加入 shell 判斷與 `--shell`/`--file` 正交參數解析（保持顯式參數舊行為，新增無法判斷時的報錯）
3. 更新安裝提示與文件，說明 bash/zsh 雙支援與 `--shell`/`--file` 用法
4. 部署後：明確指定 `--shell zsh` 的既有使用者行為與舊版完全一致；無參數且可信偵測時自動選對 rc；無法判斷時提示使用者補參數
5. 回滾：移除 `.bash` 檔案並還原 `install-coding-agent.sh` 至固定 zsh 邏輯即可

## Open Questions

- 是否需支援 `--all` 同時安裝至兩個 rc？目前不納入 MVP，若使用者同時使用兩種 shell 可明確執行兩次 `--shell bash` / `--shell zsh`，留待後續依需求追加。
- `ZDOTDIR` 在 bash 下無標準意義，已決議 bash 一律使用 `$HOME/.bashrc`，不讀取 `ZDOTDIR`。
