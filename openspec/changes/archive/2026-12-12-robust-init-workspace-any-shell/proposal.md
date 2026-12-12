# Proposal

## Why

`scripts/init-workspace.sh` 是 Herdr workspace 的唯一佈局初始化入口，設計目標是在 workspace 任意 tab 的 shell 執行即可重置為預設三 tab 佈局。實測發現在 Tab 2 以 plugin 切分出的 pane（如下方 `git-igitt`/`git-igtii` shell，關閉後又重開的衍生 shell）執行時，無法完整回復 layout：腳本在重建過程中提前終止，Tab 2 甚至 Tab 1/Tab 3 的後續步驟未被執行。進一步分析，缺陷不僅是「被關閉」一類，還包含「被保留為錨點後又被後續 `pane run` / `plugin pane open` 內容注入覆蓋」的第二類自毀。此缺陷使「任何 shell 皆可重置」的核心承諾失效，也讓使用者無法信任單一指令的回復能力。需對整個腳本進行盤整，消除與執行位置相關的兩類失敗路徑。

## What Changes

- **引入呼叫者脫離（Detached 卸載）機制**：腳本啟動時立即偵測呼叫者 pane（優先 `HERDR_PANE_ID`，fallback 以 `herdr pane list` 中可用欄位推斷），在呼叫者 pane 即將被關閉或其 shell 環境將被後續 `pane run` / `plugin pane open` 內容注入取代時，將實際重建邏輯卸載至不受影響的安全載體（背景 Detached 任務），確保即便呼叫者 pane 被關閉或內容被覆蓋，剩餘流程仍能完整執行。呼叫者 pane 在卸載完成後立即返回並顯示追蹤日誌。
- **重構 Tab 2 重建為冪等且呼叫者脫離感知（caller-aware）的原子操作**：將當前的「強制收斂到 1 再重建 3」改為明確的階段化流程：(1) 判斷呼叫者是否處於危險（待關閉集合或錨點將被內容覆蓋），如是則觸發脫離，(2) 以呼叫者安全方式清空 Tab 2，(3) 以固定順序重建下方與右上 pane，(4) 注入內容並重新命名。每一步皆檢查實際 pane 清單而非僅計數；冪等語意明確為數量/label/ratio/可觀測內容一致，pane_id 允許變更。
- **修正 Tab 1 / Tab 3 的自毀與競爭問題**：Tab 1 的比例修正與右 pane 重建（含 `ensure` 多餘 pane 收斂與 `api snapshot` ratio 偏離修正）納入相同的呼叫者脫離保護；Tab 3 的 pane 計數 bug（目前誤用 `TAB2_PANES`）修正，並將收斂條件由 `if $RESET` 改為無條件「若數量 !=1 則收斂」；舊版 herdr 無 `api snapshot` 時跳過比例檢查僅保證數量。
- **修正 Tab 2 檔案檢視器的設定載入**：目前 `herdr-file-viewer` 以二進位直跑（`run_in_pane "$TOP_LEFT" "$FV_BIN"`）時未注入 `HERDR_PLUGIN_CONFIG_DIR`，導致其無法讀取 `/opt/herdr/plugins/config/herdr-file-viewer/config.toml`（baseline、syntax 等設定失效）；改為透過 `herdr plugin config-dir herdr-file-viewer` 取得正確設定目錄並以環境變數注入後再啟動，或直接改用 `herdr plugin pane open`（其由 Herdr 自動注入該變數），確保設定一致。
- **統一前置檢查、錯誤復原與可觀測性**：整合 `HERDR_ENV` / `HERDR_WORKSPACE_ID` / `herdr` 二進位可用性檢查，明確區分「不在 Herdr 環境」、「workspace 無法推斷」、「herdr hang/非 JSON」等可重試與不可重試錯誤；所有 `pane split` / `pane close` / `plugin pane open` / `agent start` / `pane run` 失敗皆有日誌與量化重試（等待就緒最多 5 秒後重試一次），並在最終輸出 workspace 快照；部分失敗時以非零退出或明確警告摘要表達「未完整復原」。
- **保留並擴充現有選項語意**：`--reset` / `--dry-run` / `--workspace` / `--cwd` / `--no-openspec-auto-open` / `--openspec-tasks-tab` 行為保持相容；`--reset` 在新模型下為「強制重建所有 tab 的多餘 pane」，無 `--reset` 時 Tab 1 仍以增量修復為主、Tab 2 維持「一律重建為預設 3 pane」、Tab 3 改為無條件收斂；`--dry-run` 僅執行唯讀查詢且 Detached 路徑僅預覽不真實卸載，其預覽優先於 agent 靜默的空輸出。
- **文件與語言統一**：全文件統一使用「呼叫者脫離（Detached 卸載）」術語；僅修改 `scripts/init-workspace.sh` 單檔，不新增 helper 檔案；更新腳本開頭註解與 `usage()` 說明呼叫者脫離保證。

## Capabilities

### New Capabilities

- `workspace-layout`: 定義 `scripts/init-workspace.sh` 作為 Herdr workspace 三 tab 標準佈局的初始化與修復入口的行為契約，包含「任意 shell 皆可觸發且完整回復」、「呼叫者脫離（Detached 卸載）與兩類自毀避免」、「冪等/並發最終一致與比例/命名一致性」等需求。此為首次為 workspace 佈局建立的 spec。

### Modified Capabilities

- 無。本次不修改既有 `coding-agent-launcher` / `container-*` 規格；`workspace-layout` 為全新能力範圍。

## Impact

- 影響檔案：`scripts/init-workspace.sh` 單檔為唯一修改對象；不新增 `scripts/lib/` helper，無需調整 `agent/Dockerfile` 與 `.dockerignore`。
- 影響行為：從任意 Tab 任意 pane（包含 Tab 2 下方 git pane 及其作為錨點被內容覆蓋的情境、Tab 1 agent pane 的 shell 分身、Tab 3 shell）執行 `init-workspace.sh` 皆 SHALL 完整重建預設佈局；不再出現因呼叫者被關閉或被內容覆蓋導致的半完成狀態；Tab 2 上左檔案檢視器 SHALL 正確載入 `/opt/herdr/plugins/config/herdr-file-viewer/config.toml` 的設定（baseline、syntax 等）。
- 相依風險：依賴 `herdr pane` / `tab` / `agent` / `plugin` / `api snapshot` 等 CLI 的穩定性；需處理 `HERDR_PANE_ID` 未注入或舊版 herdr 缺該欄位時的保守 fallback（視為危險並觸發脫離）。
- 驗證：手動在各 tab 各 pane 執行腳本並比對最終 `pane list` 與 `api snapshot` 的 tab/pane 數量、label、split ratio 與內容（如 `pane read visible`）是否符合預期；以 `--dry-run` 與實際執行對照；並發觸發兩次驗證最終一致與日誌不覆蓋。

