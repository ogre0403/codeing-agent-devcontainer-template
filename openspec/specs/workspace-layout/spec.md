# workspace-layout Specification

## Purpose

定義 `scripts/init-workspace.sh` 作為 Herdr workspace 三 tab 標準佈局的初始化與修復入口，確保在任意 tab 的任意 shell 執行皆能完整、冪等地回復預設佈局，且不受呼叫者 pane 被重建或內容覆蓋的自毀影響。

## Requirements

### Requirement: 冪等性、並發與 Dry-run 可預測性

腳本 SHALL 具有冪等性，重複執行不應產生額外 terminal 或重複 side effect；單一 client 內並發觸發時 SHALL 透過位於每 UID 私有目錄且具無競爭互斥、逾時與訊號安全語意的序列化鎖保證一致性（涵蓋針對同一 `(machine, session)` 之同 `cwd` 或不同 `cwd` 並發呼叫）；`--dry-run` SHALL 輸出完全無副作用的條件式預覽（不呼叫任何會鎖定或啟動核心的 `hc` 子命令），且預覽輸出 SHALL 優先於 agent 靜默模式的空輸出。

#### Scenario: 重複執行結果穩定

- **WHEN** 連續兩次於同一 `--cwd` 執行 `init-workspace.sh`（第二次立即接續第一次完成後，且期間無外部修改）
- **THEN** 第二次執行後的 `hc ls --all --json` 目標具名 terminal 清單與目標 `herdr-app` document 的版本號、space/tab IDs 與佈局結構 SHALL 與第一次完成後完全一致，無額外 terminal、無重複 `doc.set` 且無重複 `hc label` 產生

#### Scenario: 並發觸發最終一致

- **WHEN** 同一 client 內兩個進程使用相同 `(入口 session, local | --on alias)` 鎖鍵（無論目標 `--cwd` 相同或不同，例如 `folder_A` 與 `folder_B`）同時觸發 `init-workspace.sh`
- **THEN** 腳本 SHALL 透過每 UID `0700` 私有目錄（`O_NOFOLLOW` + `fstat` 驗證擁有者後 `fchmod`）中依 `(entry_session, local | remote:<machine_alias>)` 編碼的同一鎖檔與可互通作業系統核心鎖（由 Bash `exec python3` 原地替換後的單一編排進程本身以 `dir_fd` + `O_NOFOLLOW` 開啟鎖檔並持有 `fcntl.flock(2)` 於 `O_CLOEXEC` FD `9`，且啟動每個外部命令時以 `close_fds=True` 關閉鎖 FD；預設逾時 `INIT_WORKSPACE_LOCK_TIMEOUT=30` 秒）序列化本機腳本執行，使正常完成之併發呼叫收斂至一致的目標具名 terminal 清單與 `herdr-app` 佈局文件（正常結束後釋放核心鎖使後續呼叫可立即重取，容許鎖檔 inode 保留以維持 `flock` 語意）
- **AND** 若先前實例遭 `SIGKILL` 中斷，本鎖保證本機腳本層級互斥且作業系統立即釋鎖、下一次執行取鎖後依當時可觀測之最新 `hc ls` 合併快照與 `doc.get("herdr-app")` 狀態預檢與處理（本鎖不保證跨 client 並發、不保證不同 `--on` 別名或回指本機的遠端別名間之本機互斥、亦不保證父進程遭 `SIGKILL` 時執行 cleanup 或取消尚未生效之在途遠端請求；跨別名或雙向別名情境依賴階段三 CAS `conflict` 重試與最終雙邊讀回驗證）
- **AND** 若等待逾時仍無法取鎖，後觸發者 SHALL 輸出逾時錯誤（含鎖路徑提示）至 stderr 並以退出碼 1 結束而不修改任何狀態

#### Scenario: Dry-run 不修改 workspace

- **WHEN** 執行 `init-workspace.sh --dry-run`（無論 `hc server` 是否已啟動或處於唯讀環境，從任意 shell 或 agent 環境）
- **THEN** 腳本 SHALL 僅輸出標註為條件式預覽的 `[dry-run]` 行（包含前置唯讀 `doc.get("herdr-app")` 檢查、階段二依目標 Core 解析 `canonical_cwd` 後決定之條件式目標 `--name` 占位符 `<role>-<cwd_hash16>`（明示權威值於實際執行時由目標 Core 解析，本機估算若存在僅作參考且標示非權威）建立 6 個 terminals、階段三 `doc.get`/`doc.set("herdr-app")` 三 tab 結構與分割比例摘要、以及 `hc label` 標記步驟），MUST NOT 呼叫 `hc server start`、`hc server status`、`hc ls`、`hc run`、`hc kill`、`hc rm`、`hc keys`、`hc label` 或 `hc connect`，亦 MUST NOT 建立鎖檔或寫入日誌檔，且 `herdr-core` 狀態在執行前後完全不變

#### Scenario: Dry-run 與 agent 靜默的優先順序

- **WHEN** 在 agent 環境（`AGENT=1`、`AI_AGENT` 已設定或父進程為 `opencode`/`codex`/`claude`）內執行 `init-workspace.sh --dry-run`
- **THEN** 腳本 SHALL 優先輸出 dry-run 預覽至可觀測位置（stderr），而非完全靜默或建立日誌檔，確保使用者能看到預覽且維持零寫檔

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

### Requirement: 以 herdr-core 啟動標準具名背景 terminals

`scripts/init-workspace.sh` SHALL 以於目標 Core 解析之 canonical `--cwd` 所產生的決定性 `--name <role>-<cwd_hash16>`（`<cwd_hash16>` 為 canonical `--cwd` SHA-256 前 16 碼，最長 28 字元）透過 `hc run --bg --no-parent --no-notify` 為目標目錄啟動 6 個標準背景 terminals，並附上 `managed_by=init-workspace`、`role=<role>`、`workspace_cwd=<cwd>`、`herdr.seen=0` 與 `herdr.title=<pane-label>` labels。

#### Scenario: 首次執行建立全部 6 個具名 terminal

- **WHEN** `hc server` 已就緒且目標機器/session 目前無屬於 `/workspaces/demo` 的受管 terminal 亦無佔用目標 `--name` 的衝突 terminal，執行 `./scripts/init-workspace.sh --cwd /workspaces/demo`
- **THEN** `hc ls --all --json` 與 labels 查詢 SHALL 包含對應 `/workspaces/demo` 的 6 個 `state == "live"` 且 `cwd` 皆為 `/workspaces/demo` 的 terminals（名稱為 `<role>-<hash16>`，如 `opencode-<hash16>`、`codex-<hash16>`、`file-viewer-<hash16>`、`openspec-<hash16>`、`git-<hash16>`、`shell-<hash16>`；分別執行 `opencode --auto`、`codex --dangerously-bypass-approvals-and-sandbox`、`herdr-file-viewer`、`herdr-openspec ui`、`git-igitt`/`git-igtii`/`git-graph` 與預設登入 shell），且各筆之 `hc get <address> --json` SHALL 皆包含 `managed_by=init-workspace`、`role=<role>`、`workspace_cwd=/workspaces/demo` 與階段三同步後之 `herdr.*` labels
- **AND** `file-viewer` terminal SHALL 直接讀取 `$XDG_CONFIG_HOME/herdr-file-viewer/config.toml` 設定，無需 `HERDR_PLUGIN_CONFIG_DIR`

#### Scenario: openspec 依目標 cwd 於有限期限內自動開啟 tasks 分頁

- **WHEN** `herdr-openspec` 可用、`OPENSPEC_AUTO_OPEN=true`（預設）時啟動目標 `--cwd` 的 `openspec` terminal
- **THEN** 腳本 SHALL 在目標機器的目標 `--cwd` 目錄透過跨平台 `python3`（不依賴 GNU `timeout`、將 `SIGTERM`→`SIGKILL` 寬限納入同一個絕對單調截止時間）之本機逾時包裝同時套用遠端與本機外層逾時執行 `openspec list --json`（遠端帶 `--on "$MACHINE" --cwd "$CWD" --timeout 5`）由 `changes` 陣列計算 active change 數量
- **AND** 當目標 `--cwd` 存在 active change 時，於單一絕對單調截止時間（`hard_deadline = monotonic_now + 10.0`，傳入每次 `run_with_timeout` 取 `min(hard_deadline, now + 3.0)`，排除 wrapper 啟動漂移）內輪詢 `hc read <address>` 與 `hc keys <address>`，於截止時間到達時送出 `SIGKILL` 並待作業系統回收後返回（若 terminal 已結束或連線失敗則提早中止），開啟第一個 active change 切至 tasks 分頁（預設 `4`，可由 `--openspec-tasks-tab` 或 `OPENSPEC_TASKS_TAB` 覆蓋）；若導覽逾時或失敗 SHALL 標記部分失敗、繼續建立其餘 terminals 並釋放鎖
- **AND** 當目標 `--cwd` 無 active change（即使呼叫目錄有）或指定 `--no-openspec-auto-open` 時 SHALL 停於 list view

#### Scenario: 單一工具缺失時降級而不中斷其餘 terminal

- **WHEN** 目標機器環境缺少部分工具（例如未安裝 `codex`、`herdr-file-viewer`、`herdr-openspec` 或 `git-igitt`）時執行腳本
- **THEN** 腳本 SHALL 經由目標 Core（`hc exec --cwd "$CWD"`，遠端帶 `--on` 並包外層本機逾時）在與 `hc run` 相同的 Core 環境下將各工具正規化為經驗證的可執行絕對路徑並以完整結構化 JSON 區分「工具不存在」與「整次探測失敗」（探測失敗須於清除舊 terminals 前中止）；已解析工具 SHALL 以絕對路徑交給 `hc run`，預設 `shell` 項目 SHALL 以無 argv 的 `hc run` 啟動以套用 Core 預設 shell 設定，缺失工具則輸出警告並略過（或降級為空 shell）且其餘可用 terminals SHALL 正常建立

### Requirement: 支援指定遠端機器與本機 session

腳本 SHALL 支援 `--on <machine>`（搭配 `hc ls --all --json` 的 `machines` 連線狀態檢查與 `address` 前綴 `<machine>/` 過濾、`hc exec --on <machine>` 以與 `hc run` 一致的工作目錄與搜尋環境檢查遠端工具與目錄、`hc run --on <machine>` 啟動、以 `<machine>/<id>` 執行 `read`/`keys`/`kill`/`rm`/`label`，並於 `doc.get`/`doc.set` 傳入 `on: "<machine>"` 使變更僅作用於目標遠端機器且文件內與 `herdr.space`/`herdr.tab` 皆儲存不帶 `<machine>/` 前綴的本地 ID）及 `--session <name>`（透過環境變數 `HC_SESSION` 選擇本機 session；遠端 session 由 `hc machine add --session` 決定）。

#### Scenario: 對遠端機器執行 dry-run 預覽

- **WHEN** 執行 `./scripts/init-workspace.sh --on box --cwd /workspaces/demo --dry-run`
- **THEN** 支援 `--on` 的預覽指令（如 `hc exec --on box`、`hc run --on box ... --cwd /workspaces/demo`、`doc.get`/`doc.set("herdr-app", on="box")`）SHALL 帶入 `--on box` 或 `on="box"`，而以 terminal address 運作的指令（如 `hc read`、`hc keys`、`hc kill`、`hc rm`、`hc label`）SHALL 使用 `box/<name-or-id>` 形式

#### Scenario: 遠端機器不存在或未連線時明確報錯

- **WHEN** 執行 `./scripts/init-workspace.sh --on unknown-box`（非 dry-run）且該機器未出現於 `hc ls --all --json` 的已連線 `machines` 清單
- **THEN** 腳本 SHALL 輸出明確錯誤至 stderr 並以非零退出碼退出，不執行任何建立或文件寫入動作

### Requirement: herdr-core 錯誤處理與可觀測性

腳本 SHALL 對 `hc` 不可用、`hc server` 無法啟動或回應超時、非零退出碼、合法錯誤 JSON 或缺少必要欄位／型別錯誤、個別 terminal 啟動失敗、以及 `hc connect` / `doc.get` / `doc.set` / `hc label` 協定不支援、格式損毀、CAS 衝突超限或逾時等情況提供明確錯誤訊息與適當退出碼；所有關鍵步驟 SHALL 輸出至 stderr 包含目標 cwd/machine/session 標識，最終 SHALL 輸出目標機器的 `hc ls` 精簡快照與佈局同步摘要；任何部分失敗或結果未驗證皆 SHALL 以非零退出碼與明確警告摘要表達，而非偽裝成功。

#### Scenario: hc 二進位不存在時明確報錯

- **WHEN** 環境中無 `hc` 可執行檔
- **THEN** 腳本 SHALL 輸出錯誤至 stderr 並以非零退出碼退出，錯誤訊息 SHALL 包含 `hc` 二進位路徑提示

#### Scenario: hc 查詢超時、非零退出、錯誤 JSON 或缺欄位時重試並阻止變更

- **WHEN** `hc ls --all --json`（`ls1`）、`hc ls --all --label managed_by=init-workspace --json`（`ls2`）、`hc get <address> --json` 或 `hc server status --json` 超過 3 秒、回傳非零退出碼、輸出非 JSON、輸出合法錯誤 JSON（如 `{"error":...}`）或缺少必要欄位／型別或列舉值不符（`ls` 摘要必含 `hidden_finished`、`terminals` 及每筆之 `address`、`cwd` 與 `state ∈ {"live","finished"}`，可選 `name`（`null` 或字串）、可選 `labels`（字串 dict）與可選 `machines`（`--on` 時必含且每筆 `MachineView` 必含 `name` 與 `state ∈ {"connecting","connected","needs_login","unreachable"}`）；對 `ls2` 全部候選、`ls1` 中任何攜帶 `labels.managed_by == "init-workspace"` 者、佔用 `target_names`、舊裸名、依批次解析後 `resolved(cwd) == canonical_cwd` 者、以及任一缺 `labels` 或與 `ls1`/`ls2` 屬性衝突之受管／撞名候選補查之 `hc get <address> --json` 必含 `address`、`name` 鍵（值為 `null` 或字串）、`cwd`、`labels`（字串 dict）與 `state ∈ {"live","finished"}`），或前置 `hc connect` / `doc.get("herdr-app")` 回應缺少必要鍵、JSON-RPC `id` 不符、非布林 uint64 範圍（`0..=2^64-1`）以外的 `version`、違反 `herdr-app@3b155aa` 已知解碼欄位型別、半行逾時或協定錯誤，或兩次 `hc ls` 查詢合併時出現對稱差集異常（`ls2 - ls1` 非空，或 `ls1 - ls2` 中在 `ls1` 已標示 `managed_by == "init-workspace"` 者）、交集屬性／`labels` 矛盾、或 `hc get` 顯示 `managed_by`/`role`/`workspace_cwd` labels 與 `ls1`/`ls2` 成員資格矛盾且有界重查（最多 1 次）後仍不一致
- **THEN** 腳本 SHALL 記錄警告至 stderr（CLI 查詢重試一次）；若仍未通過退出碼、schema/型別或跨查詢集合／標籤一致性檢核，SHALL 絕不保留過時聯集或將其視為空清單／空文件，立即以非零退出碼中止（預檢階段於零 `kill`/`rm`/`run`/`doc.set`/`label` 前中止，最終讀回階段回報「結果未驗證」）並提示檢查 `hc server status`（註：多查詢合併仍為有界觀測，不宣稱跨呼叫原子快照）

#### Scenario: 單一 terminal 啟動失敗、本機逾時或最終快照無法核對時安全對帳且不偽裝成功

- **WHEN** `hc kill`、`hc rm`、`hc run`、`hc label`、`hc connect`（`doc.get`/`doc.set`）或最終 `hc ls` 合併快照因失敗、不完整或 wrapper 觸發本機逾時（凡 wrapper 在啟動子程序前即發現 `now >= effective_end` 須直接回傳 `124` 不啟動子程序；已送出 `SIGTERM` 皆固定判定為逾時 `124`，即使子程序於寬限內自行回傳 `0` 亦不採信；忽略 `SIGTERM` 則於截止時送出 `SIGKILL`）
- **THEN** 腳本 SHALL 對所有外部 `hc` 呼叫套用跨平台單調時鐘外層逾時上限（階段三全部 `doc.get`/`doc.set`/`ls`/`get`/`label` 共用同一個絕對截止時間）並於正常結束時回收子程序；凡 `kill`/`rm`/`run` 判定逾時（遠端結果未知）時 SHALL 先重查完整 `hc ls --all --json`（`hidden_finished == 0`）依操作分別對帳：`kill` 逾時若原 `address` 已消失則視為清除完成並跳過 `rm`、若仍存在且轉為 `finished` 則續行 `rm`、若仍為 `live` 則判失敗；`rm` 逾時須確認原 `address` 自完整清單消失才算成功；`run` 逾時須確認出現不屬於建立前清單且符合受管標籤（`managed_by=init-workspace`、`role=<role>`）與目標 `cwd` 之新 live `address` 才算成功（絕不盲目重送 `hc run`）；`doc.set` 逾時須於剩餘階段三期限內重查 `doc.get` 對帳確認版本嚴格前進且目標 space 與預期提交內容精確吻合（觀測到等價收斂結果即可續行；絕不盲目重送）；`hc label` 逾時須以 `hc get` 對帳確認標籤落地且 terminal 仍為 live 受管
- **AND** 最終快照與階段三雙邊讀回 SHALL 沿用相同嚴格退出碼、schema、跨 `ls` 合併／`hc get` 補查規則、目標機器連線與 `hidden_finished == 0` 檢核；若確認操作失敗、佈局同步失敗或最終快照／雙邊讀回無法核對，SHALL 明確回報「未完整初始化」或「結果未驗證」並以非零退出碼退出

### Requirement: 前置唯讀文件能力與佈局所有權預檢

執行任何 `kill`/`rm`/`run` 變更之前，`scripts/init-workspace.sh` SHALL 透過 `hc connect` 驗證本機閘道宣告 `doc.get`/`doc.set`，並對實際目標機器（本機或 `--on <machine>`）執行唯讀 `doc.get("herdr-app")`，驗證目標可讀取、文件通過 `herdr-app@3b155aa` 完整已知解碼欄位之型別檢核、受管 space 所有權無歧義與矛盾、最終受管 space 索引落於 `hc-tui@2004b71` 可見範圍（`< 1024`）且最終文件總空間數不超過 `1024`，且無未授權跨 space 引用（含待清項目）或非標準內容衝突；任一預檢失敗皆 SHALL 於零變更前中止並以非零退出。

#### Scenario: 閘道缺能力、目標不可讀或文件違反 pinned GUI 已知解碼欄位型別時於變更前中止

- **WHEN** 本機 `hello` 未宣告 `doc.get`/`doc.set`，或對實際目標執行唯讀 `doc.get("herdr-app")` 回傳 `needs_update`、`needs_login`、`machine_unknown`、`unavailable`、逾時、非布林 uint64 範圍（`0..=2^64-1`）以外的 `version`，或 `value` 違反 `herdr-app@3b155aa` 已知解碼欄位型別（嚴格區分必填欄位、缺鍵預設但不可為 `null` 之非 `Option` 與自訂解碼例外欄位如 `spaces`/`tabs`/`Node.id`/`Node.options`/`hidden`/`floating`/`link_handlers`/`window_drag`/`window_blur`/`Float.edge`/`Float.align`/`Float.hidden`/`Line.width`/`Line.color`/`Header.program_background`/`PaneFrame.lone`，以及可為 `null` 之 `Option<T>` 欄位；包含非 `null`/非物件根值、`Node.id` 非字串、`hidden: null`、`options: null`、`gap`/`min`/`max`/`radius` 非有限數值、`Float` 欄位型別錯誤、`block` 帶 `corners`、非合法 `options`、深度超限 `> 64` 等），即使指定 `--reset` 或 `--reset --force`
- **THEN** 腳本 SHALL 在執行任何 `hc kill`、`hc rm`、`hc run`、`doc.set` 或 `hc label` 之前即中止，輸出明確原因與修復提示至 stderr 並以非零退出碼退出（遠端目標之實際 `doc.set` 寫入能力則於階段三呼叫時驗證，失敗即報錯退出非零）

#### Scenario: 重複／矛盾受管 space、跨 space 引用重疊、超容量上限或非標準受管內容時中止

- **WHEN** `herdr-app` document 存在多個 `managed_by == "init-workspace"` 且歸屬為目標 `--cwd` 的 space，或任一 `managed_by == "init-workspace"` space 同時具非空 `workspace_cwd` 與非空 `folder` 且於目標 Core 解析後（或路徑不存在時正規化後）指向不同目錄（或發生權限／迴圈解析錯誤），或任一保留 space（含手動 space 與其他 `cwd` 受管 space 的 tiled pane、節點 `floating` 與 tab 層級 `floating`）已引用將被保留的受管 live terminal 或任一排入本次清除佇列（含 `--reset` 與 `--reset --force` 直接撞名目標）之 terminal，或受管 space 在最終 `spaces` 陣列的索引將落於 `>= 1024`（超出 `hc-tui@2004b71` 前 1024 個 space 掃描視窗）或最終文件總 `spaces` 筆數 `> 1024`（例如已有 1025 個 spaces 即使目標位於索引 0），或既有同 `cwd` 受管 space 含非 terminal `mod` 或 `floating` 內容且未帶 `--reset --force`
- **THEN** 腳本 SHALL 保留既有 terminals 與 `herdr-app` document 原狀，輸出衝突之 space ID／terminal address／容量超限原因至 stderr 並以非零退出碼中止，絕不以 terminal 重疊自動接管手動 space，亦不擅自重排使用者既有非受管 spaces 或刪除其他健康 space 引用的 terminal
- **AND** 若兩個非受管手動 space 之間原本存在重複 ID，腳本 SHALL 記錄警告至 stderr 但不修改非受管 space 亦不阻擋受管 space 預檢；若同 `cwd` 受管 space 含非 terminal `mod` 或 `floating` 且帶 `--reset --force`，腳本 SHALL 先輸出明確警告再原位重建為標準受管 tabs

#### Scenario: 多工作區（folder_A 與 folder_B）並存與獨立所有權隔離

- **WHEN** 目標機器／session 已存在歸屬 `folder_A`（或其他非目標 `--cwd`）的受管 terminals 與受管 `SharedSpace`，使用者改以 `--cwd folder_B` 執行 `scripts/init-workspace.sh`（無論是否帶 `--reset` 或 `--reset --force`）
- **THEN** 腳本 SHALL 將所有其他 `cwd` 的受管 spaces 視為 `retained_spaces` 完整保留（包含其 `space.id`、`tab.id`、node IDs、佈局與 unknown 欄位），絕不自動刪除或覆寫其他 `cwd` 的健康受管 space（即使該其他 `cwd` 的 terminals 已全部離線，仍 SHALL 安全保留該孤兒歷史受管 space 並於 stderr 明確列出該孤兒 `space.id` 與 `cwd` 供使用者手動清理或重跑該 `cwd` 恢復）
- **AND** 若 `folder_B` 已存在唯一同 `cwd` 受管 space，腳本 SHALL 永遠於原陣列位置原位替換更新該筆受管 space（絕不於尾端另行新增第二筆同 `cwd` space 造成重複所有權）：其既有 `space.id` 若合法（`^sp[0-9a-f]{32}$`）且不與 `reserved_ids` 碰撞則沿用，若不合法或碰撞則於原位重新分配不碰撞的全新 `sp<32hex>` ID 並記錄警告（同時保留原陣列索引與 `SharedSpace` 層級未知欄位）；僅當 `folder_B` 原無受管 space 時才於 `spaces` 尾端新增並分配全新 `sp<32hex>`（並驗證最終索引 `< 1024`、總 `spaces` 筆數 `<= 1024` 且與所有保留空間無跨 space terminal 引用重疊）
- **AND** 若前一次對某 `cwd` 的更新於階段一清除後、階段三 `doc.set` 前中斷，下次對該 `cwd` 重跑時 SHALL 依當時最新可觀測之 live 清單與 `herdr-app` document 原位／新建收斂，不影響其他 `cwd` 已存在的受管 space

### Requirement: 透過共享 herdr-app document 同步 hc-tui 與 herdr-app 標準佈局

受管 terminals 完成建立且最終清單核對通過後，`scripts/init-workspace.sh` SHALL 以目標 `--cwd` 實際 live 受管 terminals 建構唯一決定性預期佈局樹，於共用單調時鐘階段三總期限內透過重新讀取之 `doc.get("herdr-app")` 與版本化 CAS `doc.set("herdr-app")` 寫入目標機器文件，使 `hc-tui` 與 `herdr-app` 收斂至目標 `--cwd` 的三 tab 與分割權重佈局，同時完整保留其他非受管 spaces 與其他 `cwd` 的受管 spaces 且防止跨 space 引用與受管 ID 碰撞。

#### Scenario: 完整 6 個受管 terminals 寫入標準三 tab 與分割權重

- **WHEN** 目標 `--cwd` 全部 6 個受管背景 terminals（`opencode`、`codex`、`file-viewer`、`openspec`、`git`、`shell` 角色）皆為 live，腳本同步寫入目標機器的 `herdr-app` document
- **THEN** 目標機器的 `herdr-app` document SHALL 包含唯一對應正規化目標 `--cwd`（`name: ""`、`folder` 與 `workspace_cwd` 皆為 canonical 目標 `--cwd`、`managed_by: "init-workspace"`、`id` 符 `^sp[0-9a-f]{32}$`、索引 `< 1024` 且不與保留資料（含其他 `cwd` 之受管 spaces 與手動 spaces）碰撞）的受管 space，其 `tabs` 依序為：
  1. Tab 1（`name: "① agents"`）：`root` 為 `type: "row"`，包含左 `opencode`（`size: { "weight": 2.0 }`、`title: "opencode"`）與右 `codex`（`size: { "weight": 1.0 }`、`title: "codex"`）
  2. Tab 2（`name: "② plugins+git"`）：`root` 為 `type: "column"`，上方為 `type: "row"`（`size: { "weight": 2.0 }`），其內依序為上左 `file-viewer`（`size: { "weight": 0.76 }`、`title: "tree"`）與上右 `openspec`（`size: { "weight": 0.24 }`、`title: "openspec"`）；下方為 `git`（`size: { "weight": 1.0 }`、`title: "git"`）
  3. Tab 3（`name: "③ shell"`）：`root` 為 `type: "row"`，包含單一 pane `shell`（`title: "shell"`，無多餘 `size`）
- **AND** 所有 pane 節點之 `content.terminal` SHALL 僅含目標機器本地 terminal address（不帶 `machine/` 前綴），每個 tab 之 `id` 符 `^tb[0-9a-f]{32}$` 且 `root.id == tab.id`（結構性共號規則）；除此 `root.id == tab.id` 例外外，目標受管 space 的 `space.id`、各 `tab.id` 與所有非根子樹節點 ID 彼此唯一，且全部目標 ID（含 `space.id`、`tab.id` 與所有節點 ID）皆不得與整份文件中任何保留 space（含其他 `cwd` 受管 spaces 與手動 spaces）之 ID 碰撞
- **AND** 同一 `herdr-app` document 內不同 `cwd`（例如 `folder_A` 與 `folder_B`）的受管 spaces SHALL 並存，對 `folder_B` 寫入佈局時不得更動或移除 `folder_A` 的 space

#### Scenario: 工具缺失降級或 0 個可用 live terminal 的佈局規則

- **WHEN** 部分工具缺失（或 `--reset` 保留缺工具之既有同 `cwd` live terminal）導致目標 `--cwd` 僅有子集之受管 terminals 為 live，或目標 `--cwd` 有 0 個受管 terminals 為 live
- **THEN** 存在至少 1 個目標 `--cwd` live 受管 terminal 時，腳本 SHALL 以同一決定性建構器僅排入目標 `--cwd` 實際 live 受管 terminals（單一剩餘子節點以 `type: "row"` 根包裝該單一 block 且不附多餘空容器與 `size`；無可用 terminal 的 tab 予以省略），於首次建立、冪等比對、修復與 `--reset` 共用此預期樹
- **AND** 當工具補齊後重跑腳本，目標 `--cwd` 新建立的受管 terminal SHALL 使預期樹擴充並收斂回完整三 tab 佈局
- **AND** 若目標 `--cwd` 有 0 個受管 terminals 為 live，腳本 MUST NOT 寫入 `tabs: []` 的空 space，SHALL 輸出錯誤至 stderr 並以非零退出

#### Scenario: 每輪 CAS 合併保留非受管與其他 cwd 空間並重驗結構、授權與跨 space 重疊

- **WHEN** 執行階段三 CAS 合併時，`herdr-app` document 包含使用者手動建立之其他 spaces、其他 `cwd` 的受管 spaces、其他非受管 `SharedSpace`/`SharedTab` 欄位或頂層擴充欄位
- **THEN** 每輪合併皆 SHALL 重新執行 `herdr-app@3b155aa` 完整已知解碼欄位型別檢核、受管空間所有權與授權檢核（含併發新增之非標準 `mod`/`floating`）、以及 `hc-tui` 前 1024 索引可見範圍與整份文件總 `spaces <= 1024` 容量檢查，並完整保留所有非受管 spaces 與其他 `cwd` 的受管 spaces（含其順序、mods、floats 與未知欄位）、頂層既有擴充欄位（單次腳本 CAS 保留；`herdr-app@3b155aa` GUI 寫回僅序列化 `spaces`）、以及目標同 `cwd` 受管 space 的 `SharedSpace` 層級未知欄位與同名受管 tab 之非保留擴充鍵（重建後受管 `node` 節點僅輸出標準欄位，不遷移舊 node 級未知欄位）
- **AND** 若任一其他保留 space（含手動 space 與其他 `cwd` 受管 space 的 tiled、節點 `floating` 與 tab 層級 `floating`）已引用本次目標 `--cwd` 的受管 live terminal，腳本 SHALL 保留原文件不寫入、於 stderr 列出衝突 space ID 與 terminal address 並以非零退出

#### Scenario: CAS conflict 重試、第 8 次成功語意、doc.set 逾時對帳與前段部分失敗處置

- **WHEN** `doc.set("herdr-app")` 回傳 `error.data.kind == "conflict"`、本機逾時、非衝突錯誤、版本未前進／超出 u64 上界，或階段一／二發生非致命部分失敗
- **THEN** 階段三所有 RPC 與外部 `hc` 呼叫 SHALL 共用單一單調時鐘絕對截止時間（預設 20 秒，截止後不啟動新外部命令）與跨再收斂共用之總計最多 8 次 `doc.set` 提交嘗試（第 1 至第 8 次）；僅在明確 `error.data.kind == "conflict"` 時重查最新 live terminals 與 `doc.get("herdr-app")` 後重算預期樹並重試；凡成功提交必驗證回傳 `version` 為合法 u64 且嚴格大於基底版本（`new_version > base_version`）；**第 8 次提交成功（含第 8 次逾時但對帳觀測到等價收斂結果）SHALL 正常進入補標與最終雙邊讀回**，僅在需要發起第 9 次提交時才報提交配額耗盡並中止退出非零
- **AND** `doc.set` 本機逾時為唯一可先對帳之逾時例外：MUST NOT 盲目重送，SHALL 於剩餘階段三總期限內執行唯讀 `doc.get("herdr-app")` 對帳，僅當版本嚴格前進（`new_version > base_version`）且觀測到目標受管 space 精確吻合本次預期內容（代表文件已處於等價收斂狀態，並不宣稱因果證明必為該次 RPC 提交）時判定可續行；若剩餘期限耗盡或對帳未吻合，或發生任何其他 RPC 逾時／非 `conflict` 錯誤，皆 SHALL 立即中止並以非零退出
- **AND** 階段一／二若最終 terminal 快照一致性核對失敗 SHALL 直接中止而不進入階段三；若僅有非致命部分失敗且 live 清單一致，腳本 SHALL 仍為已驗證 live terminals 同步佈局，但最終仍須輸出未完整初始化警告並以非零退出碼結束

### Requirement: 順序化標記 herdr 客戶端 labels、雙邊讀回驗證與冪等／重建語意

`scripts/init-workspace.sh` SHALL 在 `doc.set("herdr-app")` 成功後先核對目標歸屬再以最小變更鍵補寫受管 terminals 的 `herdr.space`、`herdr.tab`、`herdr.title` 與無效／缺失之 `herdr.seen`，並於補標後執行涵蓋跨 space 重疊與完整受管 terminal 集合之雙邊讀回核對；無 `--reset` 且結構、受管 ID 唯一性、權重與允許欄位全數吻合時 SHALL 零 `doc.set` 並保留既有 ID（僅當 labels 亦全數吻合時才零 `hc label`），修復或 `--reset` 時 SHALL 換發全新 `tb<32hex>` IDs 使客戶端於重讀文件後避開舊 tab 層級覆寫。

#### Scenario: 先完成 doc.set 再以最小變更鍵補標並依 Rust u64 語法保留 herdr.seen

- **WHEN** 腳本建立新受管 terminals 並執行階段三佈局同步
- **THEN** `hc run` 建立受管 terminals 時 MUST NOT 帶入 `herdr.space` 或 `herdr.tab`，而是帶入 `herdr.seen=0` 與 `herdr.title=<pane-label>`
- **AND** 補標前（含剛完成 `doc.set` 與無寫入快路徑），腳本 SHALL 核對目標 `(space_id, tab_id)` 來自最新讀回確認之文件版本且各完整 `address` 仍 live 並歸屬目標 `cwd` 受管，接著僅對實際缺失或不符之鍵執行 `hc label <address>`（`herdr.space`/`herdr.tab` 使用不帶 `machine/` 前綴的本地 ID；既有 `herdr.seen` 若符合 pinned `herdr-app` Rust `parse::<u64>()` 等價語法 `^\+?[0-9]+$` 且 `0..=2^64-1` 則原樣保留且絕不重送該鍵，僅於缺失、空白或非合法 u64 時記錄警告並補 `herdr.seen=0`；已知極端競態下若快照觀測為無效但 GUI 隨後寫入有效值，`hc label` 無條件寫入可能覆寫回 `0` 屬可恢復之暫時未讀狀態）
- **AND** 若任一 `hc label` 失敗或逾時，腳本 SHALL 以 `hc get <address> --json` 讀回對帳是否已生效且仍為 live 受管；未生效或 terminal 已結束者記錄錯誤、續查其餘項目並以非零退出（使下次正常重跑可自動修復）

#### Scenario: 最終雙邊讀回核對、安全閘門有界再收斂與觀測成功語意

- **WHEN** 目標 `--cwd` 所有受管 terminals 的補標步驟完成後（含無寫入快路徑）
- **THEN** 腳本 SHALL 讀回最新 `doc.get("herdr-app")`（重驗 `herdr-app@3b155aa` 完整已知欄位型別、無重複／矛盾受管 space、目標受管 space 索引 `< 1024` 且總 `spaces <= 1024`、受管 ID 依 `root.id == tab.id` 共號例外外非根唯一且不與保留資料碰撞、無跨 space terminal 引用重疊、目標受管 space 吻合預期樹與權重）與最新 `hc ls` 合併快照（沿用同一個兩階段快照合併與補查規則：重驗 `hidden_finished == 0`、交集一致性、目標 `--cwd` 完整受管 terminal 集合一致性、每筆目標 live 受管 terminal 之 `herdr.space == observed_space_id`、`herdr.tab == observed_tab_id`、`herdr.title == expected_title` 且 `herdr.seen` 符合 `^\+?[0-9]+$` 之合法 u64）
- **AND** 若讀回僅偵測到純佈局／標籤漂移且所有 terminal 集合不變量、授權與無衝突前提及階段三剩餘期限皆仍成立，且僅於再收斂實際需要寫入文件時才要求尚餘 `doc.set` 提交配額（亦即第 8 次 `doc.set` 已成功、文件仍吻合而僅需補標時，仍可於剩餘期限內僅補標並終驗；僅當需要發起第 9 次 `doc.set` 時才因配額耗盡中止），腳本 SHALL 執行最多 1 輪有界再收斂後再做雙邊讀回；若發現任一目標 terminal 結束／掉線、新目標名稱／非受管衝突、重複受管 space、跨 space 引用重疊、未授權 `mod`/`floating`、需發起第 9 次 `doc.set`、或再收斂後仍不一致／超限，SHALL 禁止續試、輸出「結果未驗證」至 stderr 並以非零退出（退出碼 0 僅代表最終兩次獨立讀回觀測當下兩側一致，並非跨系統原子快照隔離；後續或觀測後才到達之在途寫入仍可能改變狀態）

#### Scenario: 重複執行且結構、受管 ID 唯一性、權重與允許欄位完全吻合時跳過 doc.set 並按需補標

- **WHEN** 同 `--cwd` 的 live 受管 terminals 皆已就緒、未帶 `--reset`，且既有目標受管 space 的 `id`（合法 `sp<32hex>`、索引 `< 1024` 且總 `spaces <= 1024`、不與其他保留資料碰撞）、`name == ""`、`folder == TARGET_CWD`、`workspace_cwd == TARGET_CWD`（皆為目標 Core 解析之 canonical 路徑）、`managed_by == "init-workspace"`、合法 `tb<32hex>`／節點 ID（`root.id == tab.id`，其餘 `space.id`、`tab.id` 與非根節點 ID 彼此唯一且不與保留資料碰撞）、tab 順序與名稱、無 tab 級 `floating`、樹狀結構、本地 terminal address、pane `title`、預期權重（嚴格有限正數非布林且 `abs(actual - expected) <= 1e-3`）皆吻合，且受管節點僅含允許之標準結構鍵與預設等價值（`hidden: false`、`floating: []`，不含 `min`/`max`/`gap`/`padding`/`divider`/`background`/`border`/`radius`/`corners`/`shadow`/`focus`/`options`/`movable`/`closable`/`resizable`/`size.px`/`hidden: true` 或非空 `floating`）
- **THEN** 腳本 SHALL 跳過 `doc.set("herdr-app")`、保留既有 `space.id`、`tab.id` 與文件 `version` 不變
- **AND** 若所有目標 live 受管 terminal 之 labels 亦全數吻合且 `herdr.seen` 合法，則零 `doc.set` 且零 `hc label` 寫入；若僅部分目標 terminal labels 缺漏或不符，則仍保持零 `doc.set`（不增加 document version）且僅補寫缺漏或不符之標籤鍵

#### Scenario: --reset 或佈局偏移修復時換發全新 tab ID 以避開舊 tab 層級覆寫

- **WHEN** 執行 `--reset`，或目標 `--cwd` 既有受管 space 缺失、或其 tab 結構／成員／名稱／受管 ID 合法性與唯一性／canonical 路徑／權重／允許欄位任一項偏離預期佈局
- **THEN** 若目標 `--cwd` 已存在唯一受管 space，腳本 SHALL 永遠於其原陣列位置原位替換更新：既有 `sp<32hex>` 若合法且不與保留資料碰撞則沿用，若不合法或與保留資料碰撞則於原位重新分配不碰撞的全新 `sp<32hex>`（並記錄警告）；僅當目標 `--cwd` 原先無受管 space 時才於尾端新增並新配不碰撞之 `sp<32hex>`，且僅為目標 `--cwd` 受管 space 內所有受管 tab 分配全新唯一且不與保留資料碰撞之 `tb<32hex>`（及新 `s`/`p`，`root.id == tab.id`）IDs 後以 CAS `doc.set("herdr-app")` 寫入標準佈局（其他 `cwd` 的受管 space 與其 IDs 保持完全不變）
- **AND** 當本機或遠端 `herdr-app` 與 `hc-tui` 客戶端重新讀取更新後的 `herdr-app` document（經由 `doc` 事件或重連）後，新的 `tb<32hex>` IDs SHALL 避開 `hc-tui` 中舊 tab 鍵（`<len(m)>:<m>/space:<len>:<sp>/tab:<len>:<tb>`）的私有佈局／比例覆寫並套用標準 tab 順序、結構與權重（保留 `space.id` 時，該 `cwd` 的 space 層級自訂設定可維持不變）

### Requirement: 多工作區並存之具名 terminal 衝突預檢、兩階段重建與 --reset 保護

每個 `(machine, session)` 支援依目標 Core 上解析之 canonical `--cwd` 隔離的多組受管 terminals 並存（以 `<role>-<sha256(canonical_cwd)[:16]>` 作為 `hc` `--name`，並以 `managed_by=init-workspace`、`role`、`workspace_cwd` labels 判定歸屬），且所有操作 SHALL 以完整 `address` 進行。執行任何 `kill`/`rm`/`run` 前，腳本 SHALL 對 `hidden_finished == 0`、目標 `--cwd` 受管組、目標 `--name` 衝突項目、工具可用性、受保護呼叫者及前置唯讀 `herdr-app` document 完成整組預檢，絕不清除其他 `cwd` 的健康受管工作區。

#### Scenario: 多工作區（folder_A 與 folder_B）可依序建立並獨立共存

- **WHEN** 已在目標 `(machine, session)` 對 `--cwd /workspaces/folder_A` 執行 `init-workspace.sh` 建立 6 個 live terminals 與 `folder_A` 受管 space 後，接著在同一個 `(machine, session)` 對 `--cwd /workspaces/folder_B` 再次執行 `init-workspace.sh`（不需 `--reset` 或 `--force`）
- **THEN** 腳本 SHALL 先確定目標端基準目錄（本機為呼叫者 `$PWD`；遠端 `--on` 對非 `/` 開頭之相對 `--cwd` 先於不帶 `--cwd` 之目標 Core 探測預設基準目錄），僅於目標 `--cwd` 非 `/` 開頭時以該基準目錄加前綴合成保留全部原始區段之絕對路徑 `anchored_target_cwd`（**保留所有 symlink、`.` 與 `..` 原始區段，絕不使用 `normpath` 在 symlink 解析前詞法消去 `..`**），再於目標 Core 解析 `anchored_target_cwd` 取得 `canonical_cwd`（透過 `os.path.realpath(..., strict=True)` 與 `stat.S_ISDIR` 目錄型別檢查依作業系統真實順序解析符號連結、`.` 與 `..`），並於預檢紀錄每個候選原始路徑（包含 `anchored_target_cwd`）的解析結果 `(kind, resolved_path)` 作為**變更偵測基準（`baseline_resolved_paths`，絕不用作跳過重解析之快取）**；於後續每個安全關鍵重讀輪次（階段一逐筆清除前重查、階段三每輪 CAS、最終雙邊讀回）皆當輪重新於目標 Core 以 `strict=True` + `S_ISDIR` 批次解析 `anchored_target_cwd`（固定以該保留原始區段之絕對路徑而非未錨定相對字串，確保不受批次解析程序之工作目錄影響）與該輪所有候選路徑（`cwd`、`workspace_cwd`、`folder`），精確區分 `ENOENT`（不存在目錄／懸空 symlink）與 `EACCES`/`EPERM`/`ELOOP`/`ENOTDIR`/非目錄等錯誤；若發生非 `ENOENT` 錯誤、或 `anchored_target_cwd` 之解析結果偏離 `canonical_cwd`、或任何曾出現於 `baseline_resolved_paths` 的路徑其 `(kind, resolved_path)` 發生變化（包含 `folder` 與 `workspace_cwd` 同為 `/link` 時 `/link` 從 `/A` 改指 `/B` 之同步漂移），一律採 fail-closed 立即中止
- **AND** 腳本 SHALL 將 `folder_A` 的受管 terminals 與 `folder_A` space 視為其他 `cwd` 工作區予以完整保留、不判為衝突，並為 `folder_B` 建立各自獨立的 6 個 `<role>-<hash16_B>` live terminals 與 `folder_B` 三 tab 受管 space，最終兩個工作區並存於同一目標機器/session（即使兩個目錄具有相同 basename 如 `/a/app` 與 `/b/app`，亦透過完整 canonical 路徑之 64-bit SHA-256 摘要區隔而不依賴 basename）

#### Scenario: 重複執行不產生重複或衝突錯誤

- **WHEN** 同一 `canonical_cwd` 的 6 個合格受管具名 terminals（`managed_by=init-workspace`、`role` 屬於 6 角色之一、`workspace_cwd` 非空且於目標 Core 解析後等於 `canonical_cwd`、`cwd` 亦解析等於 `canonical_cwd`，涵蓋新制 `<role>-<hash16>` 與舊版裸名同實體目錄記錄）皆已處於 live 狀態且目標 `herdr-app` document 預檢與階段三同步／雙邊讀回驗證皆通過時再次執行 `./scripts/init-workspace.sh`
- **THEN** 腳本 SHALL 通過預檢、略過所有已存在的合格同 `cwd` 受管 live terminal，並於佈局同步與雙邊讀回驗證通過後以退出碼 0 完成且不產生重複 terminal，亦不干擾其他 `cwd` 工作區（若原有舊裸名或 symlink 舊路徑之 `space.folder`/`workspace_cwd` 尚未規範化為 `canonical_cwd`，於無 `--reset` 時續用既有同實體目錄 live terminals、不主動更改 `workspace_cwd` label，並依目標 `herdr-app` space 規範決定是否原位同步該 `space`；於 `--reset` 時重建為 `<role>-<hash16>` 與 `canonical_cwd`）

#### Scenario: 清理同 cwd 受管 finished 記錄後正常啟動

- **WHEN** 合併快照中存在同 `cwd` 合格受管之 `finished` terminal（`managed_by=init-workspace`、`role` 屬於 6 角色之一、`workspace_cwd` 非空且解析後等於 `canonical_cwd`、且 `cwd` 亦解析等於 `canonical_cwd`，例如角色為 `git`），執行 `./scripts/init-workspace.sh`
- **THEN** 腳本 SHALL 先以該記錄的 `address` 執行 `hc rm <address>`（不呼叫 `hc kill`），確認移除成功後再以 `hc run --bg --name git-<hash16>` 啟動新實例並於階段三更新目標 `--cwd` 之 `herdr-app` space（保留其他 `cwd` terminals 與 spaces）

#### Scenario: 目標名稱衝突、非受管同名、同 cwd 重複或損毀／不可確證記錄時整組中止

- **WHEN** `hc ls` 雙查詢（`hc ls --all --json` 與 `hc ls --all --label managed_by=init-workspace --json`）回報 `hidden_finished > 0` 或差集／交集屬性／labels 與 `hc get` 補查不一致且有界重查（最多 1 次）後仍不一致，或目標機器/session 存在下列任一情況：
  - 任一受管 terminal 之 `cwd` 與 `workspace_cwd` **皆非空且各自解析為存在目錄**時指向不同目錄（`resolved(cwd) != resolved(workspace_cwd)`，即使在 `--reset --force` 下亦採 fail-closed 一律拒絕，絕不猜測哪個目錄擁有該 terminal），或候選路徑解析發生 `EACCES`/`EPERM`/`ELOOP`/`ENOTDIR`/非目錄等錯誤
  - 未帶 `--reset --force` 時出現目標 `--name`（`<role>-<hash16>`）非受管佔用衝突、同 `cwd` 同角色重複 live 記錄、或可確證歸屬目標 `--cwd` 之損毀記錄（缺／空 `workspace_cwd` 但 `cwd` 解析為 `canonical_cwd`；或 `workspace_cwd` 與 `cwd` 皆非空且解析為 `canonical_cwd` 但缺 `role` 鍵、空字串 `role=""` 或非法 `role`）
  - 即使帶 `--reset --force`：(a) 佔用目標 `--name` 者為歸屬其他有效 `cwd` 的受管 terminal（有限摘要撞名時採 fail-closed 保護他用健康工作區）；(b) 存在歸屬無法確證的受管記錄（`managed_by == "init-workspace"` 但缺有效 `workspace_cwd` 與目標 `cwd` 對應）；(c) 目標 `--cwd` 損毀／重複記錄明確攜帶 `role` 鍵卻為空字串 `""`（視同無效顯式值而非缺失）或非 6 角色之一、或 `role` label 與名稱（`<role>-<hash16>`／裸名 `<role>`）所指角色互相矛盾、或缺 `role` 鍵且名稱亦無法唯一辨識為 6 角色之一；(d) 任何待清理目標（含合格重置與可清除撞名）為受保護呼叫者、對應角色目標工具缺失、或於預檢時已被任何保留 space（tiled 或 floating）引用
  - 前置唯讀 `herdr-app` 文件預檢偵測到協定不支援／違反 pinned GUI 已知解碼欄位型別／同 `cwd` 受管 space 歧義或標記矛盾／跨 space 引用衝突／超 TUI 1024 索引或總 `spaces > 1024` 容量上限／未授權 `mod` 或 `floating`
- **THEN** 腳本 SHALL 在執行任何 `kill`/`rm`/`run`/`doc.set`/`label` 之前即中止（零變更），列出原因與衝突項於 stderr 並以非零退出碼結束，絕不建立混合 `cwd` 工作區，亦不影響其他 `cwd` 工作區
- **AND** 若預檢通過後進入階段一，而在逐筆清理第 N 個（`N >= 1`）項目**之前**同時重讀 `doc.get("herdr-app")`、對該待清 `address` 重新執行 `hc get <address> --json`、並於目標 Core 當輪重新解析該 `doc` 全部候選路徑、該待清 terminal 之 `cwd`/`workspace_cwd` 及固定錨定後之 `anchored_target_cwd`（與 `baseline_resolved_paths` 比對是否改指），發現路徑異常／基準改指、該 terminal 狀態／名稱／labels／歸屬或角色已不符原預檢分類、或保留 space 新增了對該待清項目之引用，腳本 SHALL 立即停止後續清理且絕不進入階段二或階段三，以非零退出碼中止並於 stderr 明確回報已清理項目與因異常／新增引用／改指而保留之項目（不宣稱回滾已清理項目）

#### Scenario: --force 單獨使用被拒絕，--reset 與 --reset --force 僅針對目標 cwd 採兩階段清除再建立

- **WHEN** 使用者單獨傳入 `--force`（未帶 `--reset`），或針對目標 `--cwd` 傳入 `--reset` / `--reset --force`
- **THEN** 單獨 `--force` SHALL 輸出錯誤至 stderr 並以退出碼 2 退出
- **AND** `--reset` 僅清除目標 `--cwd` 自身的合格受管 terminals（不碰觸其他 `cwd` 的受管 terminals 與受管 space，且預檢及逐筆清除前確認無保留 space 引用與路徑基準未變）；`--reset --force` 預檢通過後（包含確認無「雙非空且各自解析為存在目錄之 `cwd != workspace_cwd`」實體矛盾、非他 `cwd` 受管 hash 撞名、全部待清損毀項目皆可確證歸屬目標 `cwd` 且僅容許「缺 `role` 鍵」由一致名稱推斷（`role=""` 一律視為無效並拒絕）、全部存在之角色證據一致並可唯一辨識以驗證目標工具、全部待清項目未被任何保留 space 的 tiled 或 floating 引用）SHALL 先執行第一階段（依序對待清目標——含同 `cwd` 合格受管、同 `cwd` 角色一致可辨識之缺 `workspace_cwd`／缺 `role` 鍵／重複記錄、以及直接佔用目標 `--name` 且可替換之非受管衝突項目，不含其他 `cwd` 健康受管工作區——先重讀 `doc.get("herdr-app")` 並重查該筆 `hc get <address> --json`、且當輪重新解析該文件路徑、該筆 `cwd`/`workspace_cwd` 及固定錨定後之 `anchored_target_cwd`（核對 `baseline_resolved_paths` 未漂移），確認仍符原清理資格且未新增保留引用後執行 `kill` → 等待 `finished` → `rm`；僅同本機 session 且 `address == "$HC_TERMINAL_ID"` 略過自毀並警告）；若清理中途重讀發現新引用、terminal 屬性或路徑漂移、或任一目標外部撞名／損毀衝突項目清除失敗，SHALL 立即停止且不進入建立階段（不建立任何新 terminal、不寫入 `herdr-app` document）並以非零退出（若為清理中途停止則須明確回報已清理項目與保留項目）；若目標衝突已全部清除，才進入第二階段重建（同 `cwd` 合格項目個別移除失敗時亦禁止重建該角色並計為部分失敗）與第三階段僅更新目標 `--cwd` 之 `herdr-app` space 佈局同步
