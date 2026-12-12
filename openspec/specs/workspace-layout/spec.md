# workspace-layout Specification

## Purpose

定義 `scripts/init-workspace.sh` 作為 Herdr workspace 三 tab 標準佈局的初始化與修復入口，確保在任意 tab 的任意 shell 執行皆能完整、冪等地回復預設佈局，且不受呼叫者 pane 被重建或內容覆蓋的自毀影響。

## Requirements

### Requirement: 任意 pane 皆可完整重建預設佈局

腳本 SHALL 在 workspace 內的任意 tab、任意 shell pane（含 Tab 2 下方 git-igitt pane、由 plugin 切分出的衍生 pane、Tab 1 agent 容器內的 shell、Tab 3 普通 shell）執行時，皆能完整重建預設三 tab 佈局，且最終狀態與從 Tab 3 乾淨 shell 執行的結果一致。

#### Scenario: 從 Tab 2 下方 git pane 執行仍完整重建

- **WHEN** 使用者在 Tab 2 下方執行 `git-igitt` 的 shell pane 中執行 `./scripts/init-workspace.sh`（該 pane 即將被 Tab 2 重建流程關閉）
- **THEN** 腳本 SHALL 完成所有步驟：Tab 1/Tab 2/Tab 3 的 tab 數量、pane 數量、label、split ratio 與內容皆符合預設佈局
- **AND** 腳本 SHALL NOT 因呼叫者 pane 被關閉而提前終止，退出碼 SHALL 為 0

#### Scenario: 從 Tab 2 上方 plugin 衍生 pane 執行仍完整重建

- **WHEN** 使用者在 Tab 2 上方由 file-viewer 或 openspec plugin 切分出的任意 shell pane 執行 `init-workspace.sh`
- **THEN** Tab 2 的強制三 pane 重建 SHALL 完整執行，包含上左 tree / 上右 openspec / 下方 git 三個 pane 的建立與內容注入

#### Scenario: 從 Tab 1 agent pane 的 shell 分身執行仍完整重建

- **WHEN** 使用者在 Tab 1 的 `opencode` 或 `codex` agent pane 內透過額外 shell（例如 agent 退出後的 shell）執行腳本
- **THEN** 腳本 SHALL 正確處理 Tab 1 已有 agent 的 pane，避免重複啟動或誤關呼叫者，仍完成整體佈局修復

#### Scenario: 從 Tab 3 乾淨 shell 執行保持既有行為

- **WHEN** 使用者在 Tab 3 的普通 shell 執行腳本
- **THEN** 腳本 SHALL 產生與修復前一致的預設佈局，且不因呼叫者脫離（Detached 卸載）機制引入額外延遲或多餘 pane

### Requirement: 呼叫者脫離與重建過程不中斷

腳本 SHALL 在開始重建前偵測呼叫者 pane（優先使用 `HERDR_PANE_ID`，若缺失則基於 `herdr pane list` 中可用的 workspace/tab 關聯進行最佳推斷），並在呼叫者 pane 即將被關閉或其 shell 環境將被後續內容注入取代時，將實際重建邏輯以 Detached 卸載（呼叫者脫離）方式移至安全載體；呼叫者 pane SHALL 在卸載完成後立即釋放，剩餘流程 SHALL 在安全載體中持續至完成。

#### Scenario: 呼叫者位於待關閉集合時卸載至背景任務

- **WHEN** 腳本偵測到呼叫者 pane 屬於為收斂至目標數量而需關閉的超出部分（例如 Tab 2 強制收斂到 1 時的待關閉集合）
- **THEN** 腳本 SHALL 在關閉任何 pane 之前，將後續重建邏輯以 Detached 方式啟動（背景子進程），並在原呼叫者 pane 輸出追蹤資訊後退出
- **AND** detached 任務 SHALL 繼續執行至所有 tab 重建完成，退出碼與日誌 SHALL 可被追蹤

#### Scenario: 呼叫者位於保留錨點但後續將被內容覆蓋時卸載

- **WHEN** 呼叫者 pane 被保留為 Tab 2 重建的錨點（收斂後唯一的 survivor），且後續流程將對該 pane 執行內容注入（例如啟動 file-viewer 或 openspec UI 覆蓋其 shell）
- **THEN** 腳本 SHALL 視為危險情境，同樣在內容注入前觸發 Detached 卸載，避免呼叫者的 shell 在注入中途被取代而中斷
- **AND** 卸載後的重建 SHALL 在安全載體中完成對錨點的內容注入，最終佈局與非危險路徑一致

#### Scenario: HERDR_PANE_ID 缺失時的保守 fallback

- **WHEN** 環境中未注入 `HERDR_PANE_ID` 且 `herdr pane list` 無法可靠推斷呼叫者
- **THEN** 腳本 SHALL 採用保守策略：視為潛在危險並觸發 Detached 卸載，或在已建立安全錨點後再執行關閉，確保不因關閉唯一可用 pane 而失去執行上下文

#### Scenario: 非危險路徑保持同步執行

- **WHEN** 呼叫者 pane 既不在待關閉集合，亦不在後續將被內容覆蓋的錨點（例如從 Tab 3 執行，Tab 3 重建不影響呼叫者）
- **THEN** 腳本 SHALL 保持同步執行，無需卸載至背景，且行為與卸載路徑的最終佈局一致

### Requirement: Tab 1 左右雙 agent 佈局一致性

Tab 1 SHALL 在重建後包含兩個 pane，左 pane 執行 `opencode --auto`、右 pane 執行 `codex --dangerously-bypass-approvals-and-sandbox`，左右比例為 2:1（`pane split --ratio 0.666` 容許誤差 ±0.05，若 `api snapshot` 無 ratio 欄位則跳過比例檢查僅保證數量），label 為 `① agents` 相關標記，且重複執行 SHALL NOT 產生額外 pane 或重複 agent。

#### Scenario: Tab 1 僅有單 pane 時正確分割與啟動

- **WHEN** Tab 1 因人為關閉僅剩 1 個 pane，執行腳本
- **THEN** 腳本 SHALL 向右分割出第二個 pane（ratio 0.666），並分別啟動 `opencode-left` 與 `codex-right`，最終 pane 數量為 2

#### Scenario: Tab 1 已有兩個 pane 但比例錯誤時自動修正

- **WHEN** Tab 1 已有 2 個 pane 但 `api snapshot` 顯示 split ratio 偏離 0.666 超過容許範圍
- **THEN** 腳本 SHALL 以呼叫者脫離安全方式關閉右 pane 並以正確比例重建，且若呼叫者正位於該右 pane 或右 pane 的後續操作將覆蓋呼叫者，則先觸發 Detached 卸載再執行重建

#### Scenario: Tab 1 重建時的呼叫者保護

- **WHEN** Tab 1 因 `pane 數量收斂`（如 `RESET` 模式下多餘 pane 關閉）或 `比例修正` 而需關閉 pane，且呼叫者位於其中
- **THEN** 腳本 SHALL 在關閉前觸發 Detached 卸載，剩餘的比例修正與 agent 啟動 SHALL 在安全載體中完成

#### Scenario: Tab 1 agent 已存在時跳過啟動

- **WHEN** Tab 1 的 pane 已有對應 `agent` 或 `agent_status` 為 running/idle 的 `opencode`/`codex`
- **THEN** 腳本 SHALL 跳過該 pane 的 `agent start`，而非報錯或重複建立

### Requirement: Tab 2 三 pane 佈局一致性

Tab 2 SHALL 在重建後包含三個 pane：上方左右兩個 pane（上左為 `herdr-file-viewer` 的 tree 檢視、上右為 `herdr-openspec` dashboard）與下方一個 pane（執行 `git-igitt` 或相容的 `git-igtii`/`git-graph`），上方與下方的垂直比例為 2:1（ratio 0.666 容許誤差 ±0.05），上方左右的水平比例約為 0.76（同樣容許 ±0.05，若 `api snapshot` 無 ratio 則僅保證數量），三個 pane 的 label 分別為 `tree` / `openspec` / `git`。

#### Scenario: Tab 2 強制重建為標準三 pane

- **WHEN** 執行腳本（無論是否帶 `--reset`），Tab 2 無論當前為 0/1/2/3+ pane 皆 SHALL 被重建為標準 3 pane 佈局（冪等指數量/label/ratio/內容一致，pane_id 允許變更）
- **THEN** 最終 Tab 2 的 pane 數量 SHALL 為 3，split 結構 SHALL 符合「先下切再右切」的預期順序

#### Scenario: Tab 2 上左 tree 內容正確注入

- **WHEN** `herdr-file-viewer` plugin 可用時重建 Tab 2
- **THEN** 上左 pane SHALL 顯示 File Explorer 內容（`pane read visible` 包含 `File Explorer` 或 `Directory: select a file to view`），且 SHALL 使用 `/opt/herdr/plugins/config/herdr-file-viewer/config.toml` 的設定（baseline、syntax 等），plugin 不可用時 SHALL 保持空 shell 且不阻塞後續步驟

#### Scenario: Tab 2 上左檔案檢視器正確載入設定檔

- **WHEN** `herdr-file-viewer` 以二進位直跑方式啟動（非 `plugin pane open`）
- **THEN** 腳本 SHALL 先以 `herdr plugin config-dir herdr-file-viewer` 取得設定目錄並以 `HERDR_PLUGIN_CONFIG_DIR` 環境變數注入後再執行，使其讀取 `/opt/herdr/plugins/config/herdr-file-viewer/config.toml`；若以 `plugin pane open` 啟動則 Herdr 自動注入該變數，無需額外處理
- **AND** 若設定檔不存在 SHALL 回退至預設值，不阻塞後續步驟

#### Scenario: Tab 2 上左 plugin 缺失時的降級

- **WHEN** `herdr-file-viewer` plugin 不可用或啟動失敗時重建 Tab 2
- **THEN** 上左 pane SHALL 保持普通 shell（無額外 pane 殘留），腳本 SHALL 記錄警告但繼續後續 pane 的建立

#### Scenario: Tab 2 上右 openspec 內容正確注入並自動開啟 tasks

- **WHEN** `herdr-openspec` plugin 可用且 `OPENSPEC_AUTO_OPEN=true` 時重建 Tab 2
- **THEN** 上右 pane SHALL 啟動 openspec UI 並自動選取第一個 active（或 archived）change，切至 tasks 分頁（預設按鍵 `4`，可由 `OPENSPEC_TASKS_TAB` 覆蓋）

#### Scenario: Tab 2 上右 openspec 缺失時的降級

- **WHEN** `herdr-openspec` plugin 不可用或啟動失敗時重建 Tab 2
- **THEN** 上右 pane SHALL 保持普通 shell，不阻塞下方 git pane 的建立，且不產生多餘 pane

#### Scenario: Tab 2 下方 git 內容正確注入

- **WHEN** Tab 2 重建完成後檢查下方 pane
- **THEN** 該 pane SHALL 執行 `git-igitt`（或 fallback 的 `git-igtii`/`git-graph`），`pane read visible` SHALL 包含 `Graph -` 或 `git-igitt` 標記

#### Scenario: Tab 2 下方 git 指令皆缺失時的降級

- **WHEN** 環境中 `git-igitt`/`git-igtii`/`git-graph` 皆不存在時重建 Tab 2
- **THEN** 下方 pane SHALL 保持普通 shell，腳本 SHALL 記錄警告，最終 pane 數量仍為 3，退出碼仍為 0

#### Scenario: Plugin 開啟產生額外 pane 時的處理

- **WHEN** `plugin pane open` 以非預期方式額外創建了新 pane（導致 Tab 2 pane 數量超過 3）
- **THEN** 腳本 SHALL 基於實際 `pane list` 數量檢測並關閉多餘的空 pane，使最終數量回歸 3

### Requirement: Tab 3 單 shell 保證

Tab 3 SHALL 在重建後僅包含一個 pane，label 為 `shell`，保持普通 shell 狀態，不啟動 agent 或 plugin，且重複執行腳本 SHALL NOT 累積多餘 pane。

#### Scenario: Tab 3 多 pane 時正確收斂

- **WHEN** Tab 3 因人為分割累積多個 pane，執行腳本（無論是否帶 `--reset` 皆處理）
- **THEN** 腳本 SHALL 將 Tab 3 收斂至 1 個 pane，多餘 pane SHALL 被關閉

#### Scenario: Tab 3 計數獨立於其他 tab

- **WHEN** 腳本檢查 Tab 3 的 pane 數量時，Tab 2 或 Tab 1 的 pane 數量發生變化
- **THEN** Tab 3 的判斷 SHALL 基於 Tab 3 自身的實際 pane 清單，不受其他 tab 狀態影響

### Requirement: 冪等性、並發與 Dry-run 可預測性

腳本 SHALL 具有冪等性，重複執行不應產生額外 tab/pane 或重複 side effect；並發觸發時 SHALL 保證最終一致性；`--dry-run` SHALL 準確預覽包含 Detached 卸載路徑在內的所有將執行動作，且不對實際 workspace 產生任何修改，預覽輸出 SHALL 優先於 agent 靜默模式的空輸出。

#### Scenario: 重複執行結果穩定

- **WHEN** 連續兩次執行 `init-workspace.sh`（第二次立即接續第一次完成後）
- **THEN** 第二次執行後的 workspace 快照（tab 數量、pane 數量、label、split ratio 的可觀測內容）SHALL 與第一次完成後一致（pane_id 允許變更），無額外 tab/pane 產生

#### Scenario: 並發觸發最終一致

- **WHEN** 兩個 pane 同時（或在前一次重建未完成前）觸發 `init-workspace.sh`
- **THEN** 腳本 SHALL 透過 workspace 級序列化（`flock /tmp/init-workspace.lock` 阻塞等待最多 10 秒，若 `flock` 不可用則以原子 `mkdir` 鎖實現同等互斥）保證最終快照仍為標準 3 tab / 2-3-1 pane 佈局，無殘留中間態 pane 或重複 agent
- **AND** 鎖忙時後觸發者 SHALL 等待前者完成後再執行，而非跳過或與前者交錯執行 `pane close`/`split`

#### Scenario: Dry-run 不修改 workspace

- **WHEN** 執行 `init-workspace.sh --dry-run`（從任意 pane，含 agent pane 與非 agent pane）
- **THEN** 腳本 SHALL 僅輸出 `[dry-run]` 預覽行，不執行任何 `tab create`/`pane split`/`pane close`/`agent start`/`pane run`，且 `pane list` 與 `api snapshot` 在執行前後保持不變
- **AND** dry-run 輸出 SHALL 包含 Detached 卸載路徑的預覽說明（若呼叫者處於危險集合）

#### Scenario: Dry-run 與 agent 靜默的優先順序

- **WHEN** 在 agent pane（`AGENT=1` 等）內執行 `init-workspace.sh --dry-run`
- **THEN** 腳本 SHALL 優先輸出 dry-run 預覽至可觀測位置（stderr 或日誌），而非完全靜默無輸出，確保使用者能看到預覽

### Requirement: 錯誤處理與可觀測性

腳本 SHALL 對 `herdr` 不可用、workspace 無法推斷、herdr 回應超時或非 JSON、pane 操作失敗等情況提供明確錯誤訊息與適當退出碼；所有關鍵步驟 SHALL 輸出至 stderr 包含目標 workspace 與呼叫者 pane 標識，最終 SHALL 輸出 workspace 快照摘要；部分失敗 SHALL 以非零退出碼或明確警告摘要表達「未完整復原」，而非偽裝成功。

#### Scenario: herdr 二進位不存在時明確報錯

- **WHEN** 環境中無 `herdr` 可執行檔
- **THEN** 腳本 SHALL 輸出錯誤至 stderr 並以非零退出碼退出，錯誤訊息 SHALL 包含 `herdr` 二進位路徑提示

#### Scenario: workspace 無法推斷時要求顯式指定

- **WHEN** `HERDR_WORKSPACE_ID` 未設定且 `herdr workspace list` 無法取得 focused workspace
- **THEN** 腳本 SHALL 輸出錯誤要求使用者以 `--workspace` 指定，並以非零退出碼退出

#### Scenario: herdr 無回應或回傳非 JSON 時超時重試

- **WHEN** `herdr pane list` / `tab list` / `api snapshot` 等查詢超過 3 秒無回應或輸出非 JSON
- **THEN** 腳本 SHALL 記錄警告至 stderr，重試一次，仍失敗時 SHALL 視為可重試錯誤繼續下一 tab 的重建，或對關鍵路徑（workspace 推斷）以非零退出

#### Scenario: pane 操作失敗時有限重試與日誌

- **WHEN** `pane split` / `pane close` / `pane run` 因 pane 忙碌或時序問題失敗
- **THEN** 腳本 SHALL 記錄警告至 stderr，等待 pane 就緒（最多 5 秒，每 0.3 秒檢查）後重試一次，仍失敗時 SHALL 輸出警告但繼續後續 tab 的重建

#### Scenario: agent 與 plugin 操作失敗時不致命

- **WHEN** `agent start` / `plugin pane open` 因 pane 忙碌或 plugin 未安裝而失敗
- **THEN** 腳本 SHALL 記錄警告，不中斷其他 tab 的重建，最終輸出 SHALL 包含失敗摘要

#### Scenario: 部分失敗時明確表達未完整

- **WHEN** 任意關鍵 pane 操作（tab 建立、pane split 形成基本佈局）最終失敗而導致佈局未達標準
- **THEN** 腳本 SHALL 以非零退出碼或在最終摘要中以 `警告:` 明確標示「未完整復原」，而非返回 0 並顯示 `✅ 完成`

### Requirement: 參數相容性與代理環境隔離

腳本 SHALL 保持現有 CLI 參數（`--workspace` / `--cwd` / `--reset` / `--dry-run` / `--no-openspec-auto-open` / `--openspec-tasks-tab`）的語意與預設值相容，隱藏參數 `--internal-detached` 僅供內部 Detached 卸載使用不納入相容承諾；當在 agent pane（`AGENT=1` 或父進程為 `opencode`/`codex`/`claude`）內執行時 SHALL 將重定向至日誌檔以避免污染對話框，且併發日誌 SHALL 可追蹤，日誌命名 SHALL 避免覆蓋（例如含時間戳或 PID）。

#### Scenario: 現有參數保持相容

- **WHEN** 使用者以 `init-workspace.sh --workspace w1 --cwd /path --reset --dry-run` 等既有組合執行
- **THEN** 各參數 SHALL 按既有語意生效，無 breaking change

#### Scenario: agent pane 內執行靜默處理

- **WHEN** 腳本在 `AGENT=1` 或 `AI_AGENT` 已設定、或父進程為 `opencode`/`codex`/`claude` 的 pane 內被觸發
- **THEN** 腳本 SHALL 將輸出重定向至日誌檔並靜默執行，避免 JSON 輸出污染 agent 對話框

#### Scenario: 日誌併發不覆蓋

- **WHEN** 兩個實例並發或先後執行 agent 靜默或 Detached 日誌寫入
- **THEN** 日誌 SHALL 以可追蹤方式命名（例如 `/tmp/init-workspace-detached-<pid>.log` 或含時間戳），後執行 SHALL NOT 靜默覆蓋前一次的日誌內容

#### Scenario: 參數驗證對未知參數報錯

- **WHEN** 傳入未定義參數如 `--unknown-flag`
- **THEN** 腳本 SHALL 輸出 `未知參數` 並以退出碼 2 退出，同時顯示 `usage`
