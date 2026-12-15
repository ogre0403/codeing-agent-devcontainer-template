# Spec Delta

## ADDED Requirements

### Requirement: 以 herdr-core 啟動標準具名背景 terminals

`scripts/init-workspace.sh` SHALL 以 `hc run --bg --no-parent --no-notify --name <name> --cwd <cwd>` 為目標工作目錄啟動 6 個標準具名背景 terminals：`opencode`（`opencode --auto`）、`codex`（`codex --dangerously-bypass-approvals-and-sandbox`）、`file-viewer`（`herdr-file-viewer`）、`openspec`（`herdr-openspec ui`）、`git`（依序嘗試 `git-igitt`、`git-igtii`、`git-graph`）與 `shell`（預設登入 shell），並附上 `managed_by=init-workspace`、`role=<role>` 與 `workspace_cwd=<cwd>` labels。

#### Scenario: 首次執行建立全部 6 個具名 terminal

- **WHEN** `hc server` 已就緒且目標機器/session 目前無同名 terminal，執行 `./scripts/init-workspace.sh --cwd /workspaces/demo`
- **THEN** `hc ls --all --json` SHALL 包含 `opencode`、`codex`、`file-viewer`、`openspec`、`git`、`shell` 六個 `state == "live"` 且 `cwd` 皆為 `/workspaces/demo` 的 terminals，且以各筆完整 `address` 呼叫 `hc get <address> --json` SHALL 皆包含 `managed_by=init-workspace`、`role` 與 `workspace_cwd` labels
- **AND** `file-viewer` terminal SHALL 直接讀取 `$XDG_CONFIG_HOME/herdr-file-viewer/config.toml` 設定，無需 `HERDR_PLUGIN_CONFIG_DIR`

#### Scenario: openspec 依目標 cwd 於有限期限內自動開啟 tasks 分頁

- **WHEN** `herdr-openspec` 可用、`OPENSPEC_AUTO_OPEN=true`（預設）時啟動 `openspec` terminal
- **THEN** 腳本 SHALL 在目標機器的目標 `--cwd` 目錄透過跨平台 `python3`（不依賴 GNU `timeout`、將 `SIGTERM`→`SIGKILL` 寬限納入同一個絕對單調截止時間）之本機逾時包裝同時套用遠端與本機外層逾時執行 `openspec list --json`（遠端帶 `--on "$MACHINE" --cwd "$CWD" --timeout 5`）由 `changes` 陣列計算 active change 數量
- **AND** 當目標 `--cwd` 存在 active change 時，於單一絕對單調截止時間（`hard_deadline = monotonic_now + 10.0`，傳入每次 `run_with_timeout` 取 `min(hard_deadline, now + 3.0)`，排除 wrapper 啟動漂移）內輪詢 `hc read <address>` 與 `hc keys <address>`，於截止時間到達時送出 `SIGKILL` 並待作業系統回收後返回（若 terminal 已結束或連線失敗則提早中止），開啟第一個 active change 切至 tasks 分頁（預設 `4`，可由 `--openspec-tasks-tab` 或 `OPENSPEC_TASKS_TAB` 覆蓋）；若導覽逾時或失敗 SHALL 標記部分失敗、繼續建立其餘 terminals 並釋放鎖
- **AND** 當目標 `--cwd` 無 active change（即使呼叫目錄有）或指定 `--no-openspec-auto-open` 時 SHALL 停於 list view

#### Scenario: 單一工具缺失時降級而不中斷其餘 terminal

- **WHEN** 目標機器環境缺少部分工具（例如未安裝 `codex`、`herdr-file-viewer`、`herdr-openspec` 或 `git-igitt`）時執行腳本
- **THEN** 腳本 SHALL 經由目標 Core（`hc exec --cwd "$CWD"`，遠端帶 `--on` 並包外層本機逾時）在與 `hc run` 相同的 Core 環境下將各工具正規化為經驗證的可執行絕對路徑並以完整結構化 JSON 區分「工具不存在」與「整次探測失敗」（探測失敗須於清除舊 terminals 前中止）；已解析工具 SHALL 以絕對路徑交給 `hc run`，預設 `shell` 項目 SHALL 以無 argv 的 `hc run` 啟動以套用 Core 預設 shell 設定，缺失工具則輸出警告並略過（或降級為空 shell）且其餘可用 terminals SHALL 正常建立

### Requirement: 具名 terminal 的整組衝突預檢、兩階段重建與 --reset 保護

每個 `(machine, session)` 僅管理單一組受管 terminals，且所有操作 SHALL 以完整 `address` 進行。執行任何 `kill`/`rm`/`run` 前，腳本 SHALL 驗證 `hidden_finished == 0` 並對全部 6 項的 `live`/`finished` 歸屬、工具可用性與跨 `cwd` 受保護呼叫者完成整組預檢：未授權衝突或不可替換的跨 `cwd` 項目須整組中止；單獨 `--force` 以退出碼 2 拒絕；跨 `cwd` 重建須先確認全部舊 `cwd` 衝突皆已成功清除才可建立任何新 `cwd` terminal。

#### Scenario: 重複執行不產生重複或衝突錯誤

- **WHEN** 同一 `--cwd` 的 6 個受管具名 terminals 皆已處於 live 狀態時再次執行 `./scripts/init-workspace.sh`
- **THEN** 腳本 SHALL 通過預檢、略過所有已存在的同 `cwd` 受管 live terminal，以退出碼 0 完成且不產生重複 terminal

#### Scenario: 清理同 cwd 受管 finished 記錄後正常啟動

- **WHEN** `hc ls --all --json` 中存在同 `cwd` 且帶 `managed_by=init-workspace` 的 `finished` terminal `git`，執行 `./scripts/init-workspace.sh`
- **THEN** 腳本 SHALL 先以該記錄的 `address` 執行 `hc rm <address>`（不呼叫 `hc kill`），確認移除成功後再以 `hc run --bg --name git` 啟動新實例

#### Scenario: 跨 cwd、非受管（含 finished）、缺工具跨 cwd 項目或 hidden_finished 非零時整組中止

- **WHEN** `hc ls --all --json` 回報 `hidden_finished > 0`，或目標機器/session 已存在任一不同 `cwd` / 非受管的同名 terminal（live 或 finished）且未帶 `--reset --force`，或 `--reset --force` 下存在屬於舊 `cwd` 的受保護呼叫者或目標工具缺失而無法替換的跨 `cwd` 舊 terminal
- **THEN** 腳本 SHALL 在執行任何 `kill`/`rm`/`run` 之前即中止，列出原因與衝突項於 stderr 並以非零退出碼結束，絕不建立混合 `cwd` 工作區

#### Scenario: --force 單獨使用被拒絕，--reset --force 採兩階段清除再建立

- **WHEN** 使用者單獨傳入 `--force`（未帶 `--reset`），或於跨 `cwd` 衝突環境傳入 `--reset --force`
- **THEN** 單獨 `--force` SHALL 輸出錯誤至 stderr 並以退出碼 2 退出
- **AND** `--reset --force` 預檢通過後 SHALL 先執行第一階段（依序對待清目標執行 `kill` → 等待 `finished` → `rm`；僅同本機 session 且 `address == "$HC_TERMINAL_ID"` 略過自毀並警告）；若任一跨 `cwd` 舊項目清除失敗，SHALL 中止而不進入建立階段（不建立任何新 `cwd` terminal）並以非零退出；若全部跨 `cwd` 舊項目皆已清除，才進入第二階段重建（同 `cwd` 個別移除失敗時亦禁止對該名稱執行 `hc run` 並計為部分失敗）

### Requirement: 支援指定遠端機器與本機 session

腳本 SHALL 支援 `--on <machine>`（搭配 `hc ls --all --json` 的 `machines` 連線狀態檢查與 `address` 前綴 `<machine>/` 過濾、`hc exec --on <machine>` 以與 `hc run` 一致的工作目錄與搜尋環境檢查遠端工具與目錄、`hc run --on <machine>` 啟動、並以 `<machine>/<id>` 執行 `read`/`keys`/`kill`/`rm`）及 `--session <name>`（透過環境變數 `HC_SESSION` 選擇本機 session；遠端 session 由 `hc machine add --session` 決定）。

#### Scenario: 對遠端機器執行 dry-run 預覽

- **WHEN** 執行 `./scripts/init-workspace.sh --on box --cwd /workspaces/demo --dry-run`
- **THEN** 支援 `--on` 的預覽指令（如 `hc exec --on box`、`hc run --on box ... --cwd /workspaces/demo`）SHALL 帶入 `--on box`，而以 terminal address 運作的指令（如 `hc read`、`hc keys`、`hc kill`、`hc rm`）SHALL 使用 `box/<name-or-id>` 形式

#### Scenario: 遠端機器不存在或未連線時明確報錯

- **WHEN** 執行 `./scripts/init-workspace.sh --on unknown-box`（非 dry-run）且該機器未出現於 `hc ls --all --json` 的已連線 `machines` 清單
- **THEN** 腳本 SHALL 輸出明確錯誤至 stderr 並以非零退出碼退出，不執行任何建立動作

### Requirement: herdr-core 錯誤處理與可觀測性

腳本 SHALL 對 `hc` 不可用、`hc server` 無法啟動或回應超時、非零退出碼、合法錯誤 JSON 或缺少必要欄位／型別錯誤、個別 terminal 啟動失敗等情況提供明確錯誤訊息與適當退出碼；所有關鍵步驟 SHALL 輸出至 stderr 包含目標 cwd/machine/session 標識，最終 SHALL 輸出目標機器的 `hc ls` 精簡快照；部分失敗 SHALL 以非零退出碼與明確警告摘要表達「未完整初始化」，而非偽裝成功。

#### Scenario: hc 二進位不存在時明確報錯

- **WHEN** 環境中無 `hc` 可執行檔
- **THEN** 腳本 SHALL 輸出錯誤至 stderr 並以非零退出碼退出，錯誤訊息 SHALL 包含 `hc` 二進位路徑提示

#### Scenario: hc 查詢超時、非零退出、錯誤 JSON 或缺欄位時重試並阻止變更

- **WHEN** `hc ls --all --json`、`hc get <address> --json` 或 `hc server status --json` 超過 3 秒、回傳非零退出碼、輸出非 JSON、輸出合法錯誤 JSON（如 `{"error":...}`）或缺少必要欄位／型別或列舉值不符（`ls --all` 摘要必含 `hidden_finished`、`terminals` 及每筆之 `address`、`cwd` 與 `state ∈ {"live","finished"}`，可選 `name`（`null` 或字串）、可選 `labels`（字串 dict）與可選 `machines`（`--on` 時必含且每筆 `MachineView` 必含 `name` 與 `state ∈ {"connecting","connected","needs_login","unreachable"}`）；對缺 `labels` 之受管候選記錄補查之 `hc get <address> --json` 必含 `address`、`name` 鍵（值為 `null` 或字串）、`cwd`、`labels`（字串 dict）與 `state ∈ {"live","finished"}`）
- **THEN** 腳本 SHALL 記錄警告至 stderr 並重試一次；若仍未通過退出碼與 schema/型別檢核，SHALL 絕不將其視為空清單或無關項目，立即以非零退出碼中止於變更前（零 `kill`/`rm`/`run`）並提示檢查 `hc server status`

#### Scenario: 單一 terminal 啟動失敗、本機逾時或最終快照無法核對時安全對帳且不偽裝成功

- **WHEN** `hc kill`、`hc rm`、`hc run` 或最終 `hc ls --all --json` 快照因失敗、不完整或 wrapper 觸發本機逾時（凡 wrapper 在啟動子程序前即發現 `now >= effective_end` 須直接回傳 `124` 不啟動子程序；已送出 `SIGTERM` 皆固定判定為逾時 `124`，即使子程序於寬限內自行回傳 `0` 亦不採信；忽略 `SIGTERM` 則於截止時送出 `SIGKILL`）
- **THEN** 腳本 SHALL 對所有外部 `hc` 呼叫套用跨平台單調時鐘外層逾時上限；凡 `kill`/`rm`/`run` 判定逾時（遠端結果未知）時 SHALL 先重查完整 `hc ls --all --json`（`hidden_finished == 0`）依操作分別對帳：`kill` 逾時若原 `address` 已消失則視為清除完成並跳過 `rm`、若仍存在且轉為 `finished` 則續行 `rm`、若仍為 `live` 則判失敗；`rm` 逾時須確認原 `address` 自完整清單消失才算成功；`run` 逾時須確認出現不屬於建立前清單且符合受管標籤與目標 `cwd` 之新 live `address` 才算成功（絕不盲目重送 `hc run`）
- **AND** 最終快照 SHALL 沿用相同嚴格退出碼、schema、目標機器連線與 `hidden_finished == 0` 檢核；若確認操作失敗或最終快照無法取得／未通過核對，SHALL 明確回報未完整初始化或「結果未驗證」並以非零退出碼退出

## MODIFIED Requirements

### Requirement: 冪等性、並發與 Dry-run 可預測性

腳本 SHALL 具有冪等性，重複執行不應產生額外 terminal 或重複 side effect；單一 client 內並發觸發時 SHALL 透過位於每 UID 私有目錄且具無競爭互斥、逾時與訊號安全語意的序列化鎖保證一致性；`--dry-run` SHALL 輸出完全無副作用的條件式預覽（不呼叫任何會鎖定或啟動核心的 `hc` 子命令），且預覽輸出 SHALL 優先於 agent 靜默模式的空輸出。

#### Scenario: 重複執行結果穩定

- **WHEN** 連續兩次執行 `init-workspace.sh`（第二次立即接續第一次完成後）
- **THEN** 第二次執行後的 `hc ls --all --json` 目標具名 terminal 清單 SHALL 與第一次完成後一致，無額外 terminal 產生

#### Scenario: 並發觸發最終一致

- **WHEN** 同一 client 內兩個進程針對相同目標同時觸發 `init-workspace.sh`
- **THEN** 腳本 SHALL 透過每 UID `0700` 私有目錄（`O_NOFOLLOW` + `fstat` 驗證擁有者後 `fchmod`）中編碼後的同一鎖檔與可互通作業系統核心鎖（由 Bash `exec python3` 原地替換後的單一編排進程本身以 `dir_fd` + `O_NOFOLLOW` 開啟鎖檔並持有 `fcntl.flock(2)` 於 `O_CLOEXEC` FD `9`，且啟動每個外部命令時以 `close_fds=True` 關閉鎖 FD；預設逾時 `INIT_WORKSPACE_LOCK_TIMEOUT=30` 秒）序列化本機腳本執行，使正常完成之併發呼叫收斂至一致的目標具名 terminal 清單
- **AND** 若先前實例遭 `SIGKILL` 中斷，本鎖保證本機腳本層級互斥且立即釋鎖、下一次執行取鎖後依當時可觀測之最新 `hc ls --all --json` 狀態預檢與處理；若先前已在途之遠端請求於新一輪預檢之後才生效，將於最終快照檢查或下次重跑時被偵測回報（本鎖不保證跨 client 並發或尚未生效之在途遠端請求取消）
- **AND** 若等待逾時仍無法取鎖，後觸發者 SHALL 輸出逾時錯誤（含鎖路徑提示）至 stderr 並以退出碼 1 結束而不修改任何狀態

#### Scenario: Dry-run 不修改 workspace

- **WHEN** 執行 `init-workspace.sh --dry-run`（無論 `hc server` 是否已啟動或處於唯讀環境，從任意 shell 或 agent 環境）
- **THEN** 腳本 SHALL 僅輸出標註為條件式預覽的 `[dry-run]` 行，MUST NOT 呼叫 `hc server start`、`hc server status`、`hc ls`、`hc run`、`hc kill`、`hc rm` 或 `hc keys`，且 `herdr-core` 狀態在執行前後完全不變

#### Scenario: Dry-run 與 agent 靜默的優先順序

- **WHEN** 在 agent 環境（`AGENT=1`、`AI_AGENT` 已設定或父進程為 `opencode`/`codex`/`claude`）內執行 `init-workspace.sh --dry-run`
- **THEN** 腳本 SHALL 優先輸出 dry-run 預覽至可觀測位置（stderr 或日誌），而非完全靜默無輸出，確保使用者能看到預覽

### Requirement: 參數相容性與代理環境隔離

腳本 SHALL 支援 `--cwd`、`--reset`、`--force`、`--dry-run`、`--no-openspec-auto-open`、`--openspec-tasks-tab`、`--on` 與 `--session` 參數（移除舊版 `herdr` 之 `--workspace` 參數，不保留向後相容）；當在 agent 環境內執行時 SHALL 將輸出重定向至含時間戳與 PID 的獨立日誌檔以避免污染對話框與併發覆蓋。

#### Scenario: 現有參數保持相容

- **WHEN** 使用者以 `init-workspace.sh --cwd /path --reset --dry-run` 等組合執行
- **THEN** 各參數 SHALL 按預期語意生效並輸出預覽

#### Scenario: agent pane 內執行靜默處理

- **WHEN** 腳本在 `AGENT=1` 或 `AI_AGENT` 已設定、或父進程為 `opencode`/`codex`/`claude` 的環境內被觸發
- **THEN** 腳本 SHALL 將輸出重定向至日誌檔並靜默執行，避免 JSON 輸出污染 agent 對話框

#### Scenario: 日誌併發不覆蓋

- **WHEN** 兩個實例並發或先後執行 agent 靜默日誌寫入
- **THEN** 日誌 SHALL 以含時間戳與 PID 的獨立檔名建立（例如 `/tmp/init-workspace-agent-<ts>-<pid>.log`），後執行者 SHALL NOT 覆蓋先前日誌

#### Scenario: 參數驗證對未知參數報錯

- **WHEN** 傳入未定義參數（例如 `--unknown-flag` 或已移除的 `--workspace`）
- **THEN** 腳本 SHALL 輸出 `未知參數` 並以退出碼 2 退出，同時顯示 `usage`

## REMOVED Requirements

### Requirement: 任意 pane 皆可完整重建預設佈局

**Reason**: `herdr-core`（`hc`）採無介面扁平 terminal 模型，不再存在舊版 Herdr TUI 的 tab 與 pane 分割概念，視覺佈局改由 Herdr App 等 client 端管理。
**Migration**: 改為透過 `./scripts/init-workspace.sh` 建立標準具名背景 terminals，並由 Herdr App 或 `hc attach <name>` 連線檢視。

### Requirement: 呼叫者脫離與重建過程不中斷

**Reason**: `hc run --bg` 為新增背景 terminal，不會強制收斂或覆蓋呼叫者所在的 pane，無需舊版 `HERDR_PANE_ID` 偵測與 `setsid --internal-detached` 自毀脫離機制。
**Migration**: 直接於任意 shell 執行 `init-workspace.sh`；若於同 session 受管 terminal 內執行 `--reset`，腳本會比對完整 session 與 `$HC_TERMINAL_ID` 略過自毀。

### Requirement: Tab 1 左右雙 agent 佈局一致性

**Reason**: `herdr-core` 不提供 tab、split ratio 或 `herdr agent start` / `api snapshot` API。
**Migration**: 改由 `opencode` 與 `codex` 兩個具名背景 terminals 取代，排布由 Herdr App client 端決定。

### Requirement: Tab 2 三 pane 佈局一致性

**Reason**: `herdr-core` 不提供 tab/pane 分割與 `herdr plugin pane open` / `herdr plugin config-dir` API。
**Migration**: 改由 `file-viewer`（直跑 `/usr/local/bin/herdr-file-viewer`，讀取 `/opt/herdr-file-viewer/config.toml`）、`openspec`（直跑 `/usr/local/bin/herdr-openspec ui`）與 `git`（直跑 `git-igitt`）三個具名背景 terminals 取代。

### Requirement: Tab 3 單 shell 保證

**Reason**: `herdr-core` 不提供 tab 與多 pane 收斂概念。
**Migration**: 改由名為 `shell` 的具名背景 terminal 取代。

### Requirement: 錯誤處理與可觀測性

**Reason**: 舊需求綁定舊版 `herdr` 二進位、`HERDR_WORKSPACE_ID`、`pane split`/`close`/`run` 與 `plugin pane open` 的錯誤分類與重試語意。
**Migration**: 由新增的 `herdr-core 錯誤處理與可觀測性` 需求取代，改以 `hc`、`hc server` 與 `hc run --bg` 的錯誤處理與快照語意驗證。
