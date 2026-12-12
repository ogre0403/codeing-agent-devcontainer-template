# Design

## Context

`scripts/init-workspace.sh`（806 行）是 Herdr workspace 佈局的唯一初始化入口，目標三 tab 結構為 Tab 1（左右雙 agent，2:1）、Tab 2（上二下一，2:1 + 0.76，上左 tree / 上右 openspec / 下方 git-igitt）、Tab 3（單 shell）。目前實作已具備 `ensure_tabs` / `ensure_tab_pane_count` / `wait_pane_ready` / `start_agent`（含 `HERDR_PANE_ID` 延後啟動）/ `run_in_pane` 等 helper，但存在結構性缺陷：

- **自毀 pane（關閉與內容覆蓋兩類）**：Tab 2 採「強制收斂到 1 再重建 3」的無條件重建，但 `ensure_tab_pane_count "$TAB2" 1` 會關閉呼叫者所在 pane（例如下方 git pane），導致腳本進程被連帶終止；即便呼叫者被保留為唯一的 survivor，其後續對該 pane 的 `pane run` / `plugin pane open` 內容注入會取代呼叫者的 shell 環境，同樣在中途中斷執行。`start_agent` 雖對 `HERDR_PANE_ID == pane_id` 有延後啟動保護，Tab 2 流程完全無此保護。
- **計數與變數錯誤**：Tab 3 的 `TAB3_COUNT` 誤用 `TAB2_PANES`；Tab 1 比例檢查僅在特定分支執行，dry-run 與實際路徑不一致；`tab list` 的 `pane_count` 與實際 `pane list` 可能不一致時無校驗。
- **前置檢查脆弱**：`HERDR_PANE_ID` 未注入時無可靠 fallback；`herdr workspace list` 解析失敗時錯誤訊息不明確；`herdr_json` 無超時處理，對 hang 或非 JSON 無重試。
- **需求強度提升**：使用者明確要求「盤整整個 script，任何 shell 皆可回復預設 layout」，需從單點修補提升為系統性呼叫者脫離（Detached 卸載）重構。

約束：僅改 `scripts/init-workspace.sh` 單檔，不新增獨立 helper 檔案；不引入新的外部依賴；保留所有現有 CLI 參數語意（隱藏的 `--internal-detached` 除外）；相容舊版 herdr（可能無 `HERDR_PANE_ID` 或 `api snapshot`）；`agent/Dockerfile` 與 `.dockerignore` 無需變更，因無新增檔案需打包。

## Goals / Non-Goals

**Goals:**

- 在任意 tab 任意 shell 執行皆能完整重建預設三 tab 佈局，消除「被關閉」與「被內容覆蓋」兩類自毀導致的半完成狀態。
- 將 Tab 2 重建、Tab 1 比例修正、Tab 3 收斂等會關閉 pane 或覆蓋內容的操作，統一納入呼叫者脫離（Detached 卸載）保護。
- 修正已知變數/計數 bug，統一錯誤處理與可觀測性（stderr 日誌 + 最終快照 + dry-run 完整預覽，含部分失敗的明確退出碼）。
- 保持冪等性與既有參數相容，並定義並發觸發時的最終一致語意，提案與 spec 的所有 scenario 皆可被手動驗證。

**Non-Goals:**

- 不新增獨立的常駐 daemon 或 Herdr plugin；僅以一次性 Detached 任務實現，並發時以後寫勝出（後完成者覆蓋前者）處理，不引入佈局鎖。
- 不改變三 tab 佈局本身的定義（比例、label、內容），僅改變「如何達到」該佈局的路徑。
- 不處理 Herdr server 本身崩潰或 workspace 被刪除等基礎設施故障，僅處理「Herdr 可用但 layout 錯亂」的修復場景。
- 不重寫 `herdr` CLI 介面，僅在其現有 `tab` / `pane` / `agent` / `plugin` / `api snapshot` 子命令上構建；若 `api snapshot` 缺失則跳過比例檢查。

## Decisions

### 決策 1：呼叫者偵測與 Detached 卸載（呼叫者脫離）機制

- **內容**：
  - 腳本入口新增 `detect_caller_pane()`：優先讀 `HERDR_PANE_ID`；若為空或對應 pane 不在 `pane list` 中，則基於 `herdr pane list` 中可用的 `workspace_id`/`tab_id`/`cwd`/`focused` 等欄位進行最佳推斷；若仍無法可靠推斷，則採用保守策略視為危險。
  - 新增 `is_caller_in_danger()`：在任何 `pane close` 前計算即將被關閉的集合（為收斂至目標數量的超出部分），以及「呼叫者為保留錨點但後續將被 `pane run` / `plugin pane open` 內容注入覆蓋」的情境，兩者皆視為危險。
  - 若 `is_caller_in_danger` 為 true 且尚未處於 Detached 模式（以 `_INIT_WORKSPACE_DETACHED=1` 環境變數標記，該變數僅在 Detached 子進程內設定且不繼承至新創 pane，實作以 `env -u` 或不在新 pane 環境中傳播方式隔離），則執行卸載：將當前腳本參數與 workspace/cwd 以位置參數安全傳遞（使用 `printf %q` 或 bash 陣列，避免空白與特殊字元注入），以 `setsid bash --noprofile --norc -c 'exec "$1" "${@:2}"' _ "$SCRIPT_PATH" --internal-detached ... < /dev/null > "/tmp/init-workspace-detached-$$.log" 2>&1 &` 方式在新 session 啟動 Detached 背景實例（`&` 確保呼叫者立即返回不阻塞，或等價的 `setsid "$SCRIPT_PATH" --internal-detached ... < /dev/null > "/tmp/..." 2>&1 &`），輸入輸出重定向至含 PID 的日誌（避免併發覆蓋），並在原呼叫者 pane 輸出「已卸載至背景，追蹤日誌 /tmp/init-workspace-detached-<pid>.log」後立即 `exit 0`。Detached 實例繼承所有參數並跳過二次卸載檢查，直接執行完整重建；參數傳遞以含空白與特殊字元的路徑驗證，且驗證呼叫者先返回、Detached 仍持續執行。
  - 新增 `--internal-detached` 隱藏參數（不顯示於 `usage()`），僅供內部卸載時使用，避免使用者誤用；此參數不納入 Spec 的相容性承諾。
  - 乾跑分支：若 `is_caller_in_danger` 為 true 且為 `--dry-run`，則不真實 `setsid`，僅輸出 `[dry-run] 將卸載至背景: ... --internal-detached` 預覽行。
- **理由**：直接在呼叫者 pane 內 `pane close` 自己是自殺操作，而「保留錨點後對其注入內容」同樣會取代呼叫者的 shell。唯一安全路徑是讓「關閉/覆蓋者」與「被關閉/覆蓋者」不在同一進程樹。`setsid` 使子進程脫離原 session，配合重定向至獨立日誌，可在 caller pane 被關閉或內容被取代後繼續執行；用位置參數而非 `eval` 拼接避免注入。
- **替代方案**：
  - 在呼叫者 pane 內先 `pane create` 一個錨點再關閉其他 pane → 仍需呼叫者存活以執行 `pane create`，若呼叫者是唯一 pane 且被計為待關閉則無基準；且無法解決錨點內容覆蓋問題。
  - 透過 `herdr pane run <safe-pane> "<script>"` 委派 → 依賴存在 safe pane，且 `pane run` 可能因目標 pane 忙碌失敗；同樣無法保證 survivor 內容覆蓋的安全性。
  - 不卸載而改「跳過呼叫者 pane 的關閉/覆蓋」→ 破壞「一律重建 3 pane」的可預期語意，殘留舊 pane 或舊內容。
- **驗證**：在 Tab 2 下方 git pane 與 Tab 2 錨點 pane 分別執行腳本，觀察原 pane 立即返回並提示 Detached，日誌 `/tmp/init-workspace-detached-<pid>.log` 顯示完整重建步驟，`pane list` 最終為 3 pane 標準佈局；`ps -o pid,ppid,stat,cmd` 確認 Detached 進程 PPID 為 1 且不受原 pane 關閉/內容覆蓋影響；在 `--dry-run` 下僅輸出預覽不真實卸載。

### 決策 2：Tab 2 原子化重建與冪等保證

- **內容**：
  - 將 Tab 2 重建封裝為 `rebuild_tab2()` 函數，內部階段：(1) 取得當前 pane 清單並依決策 1 判斷呼叫者是否處於危險（待關閉或錨點將被覆蓋），如是則觸發 Detached 卸載（或在已卸載的 Detached 實例中繼續），(2) `ensure_tab_pane_count "$TAB2" 1` 收斂到單錨點（錨點優先保留通過呼叫者脫離檢查後的 survivor，若呼叫者已卸載則任意保留一個），(3) 以錨點為基準先 `pane split --direction down --ratio 0.666` 得 `BOTTOM`，再 `pane split --direction right --ratio 0.76` 得 `TOP_RIGHT`，(4) 依序注入 `herdr-file-viewer` / `herdr-openspec` / `git-igitt` 內容，(5) 重新命名並驗證 `pane read visible`。
  - 每個 `pane split` 後立即驗證新 pane 是否出現在 `pane list` 中，失敗則重試一次並記錄警告；`open_plugin_pane` 的多餘 pane 檢測改為基於實際 `pane list` 數量而非固定閾值（若新數量 >3 則關閉多餘空 pane）。
  - 即便 Tab 2 已是 3 pane 標準佈局，仍執行重建以保證內容一致性（冪等指最終數量/label/ratio/可觀測內容一致，pane_id 允許變更，不校驗 pane_id 保持不變）；在 dry-run 中明確標示強制重建預覽。
  - 檔案檢視器設定注入：`herdr-file-viewer` 以二進位直跑時 SHALL 先執行 `HERDR_PLUGIN_CONFIG_DIR="$(herdr plugin config-dir herdr-file-viewer)"` 取得設定目錄（預期 `/opt/herdr/plugins/config/herdr-file-viewer`）並以環境變數注入後再啟動，確保讀取 `config.toml` 的 baseline、syntax 等設定；若以 `herdr plugin pane open` 啟動則由 Herdr 自動注入，無需額外處理；設定缺失時回退預設值。
  - 降級策略：`herdr-file-viewer` / `herdr-openspec` 缺失或 `plugin pane open` 失敗時保留普通 shell 並記錄警告；`git-igitt` 系列皆缺失時下方 pane 保持 shell；額外 pane 產生時自動回歸 3。
- **理由**：當前 Tab 2 邏輯與卸載檢查分離，且依賴全局變數 `TOP_LEFT` / `BOTTOM`，難以測試呼叫者脫離。原子化函數使「是否卸載」的決策點單一化，且 split 順序固定可保證比例符合預期；明確冪等語意避免「重建 vs 不變」的爭議。
- **替代方案**：
  - 僅當 Tab 2 不符合預期時重建（條件重建）→ 需精確比對內容與比例，複雜且可能漏掉 plugin 內容失效的情況；強制重建語意更簡單可預測，且 pane_id 變更被明確允許。
  - 保留現有 inline 邏輯僅加卸載檢查 → 仍分散在 `main()` 中，可讀性與可測試性差，且無法處理錨點內容覆蓋。
- **驗證**：執行 `./scripts/init-workspace.sh` 後 `herdr pane list` 對 Tab 2 回報 3，`herdr api snapshot` 中 Tab 2 的兩個 split ratio 分別約 0.666 與 0.76（±0.05，若無 snapshot 則僅校驗數量）；`pane read visible` 對三個 pane 分別包含 File Explorer / openspec 關鍵字 / Graph-；檢查檔案檢視器設定的實際生效：`herdr pane read <TOP_LEFT>` 的 syntax 高亮符合 `config.toml` 的 `syntax = "bat --color=always ..."` 設定，或直接檢查启动命令包含 `HERDR_PLUGIN_CONFIG_DIR=`；連續兩次執行後快照的數量/label/ratio/內容一致。

### 決策 3：Tab 1 比例修正與 Tab 3 收斂的呼叫者脫離統一

- **內容**：
  - Tab 1 的所有關閉路徑（`ensure_tab_pane_count` 多餘 pane 收斂、比例檢查 `herdr api snapshot` 讀 ratio 偏離 0.666 超容許範圍時的 `pane close` + `pane split --ratio 0.666` 重建、`--reset` 下的強制收斂）皆納入 `is_caller_in_danger` 檢查，若呼叫者為待關閉 pane 或為將被內容覆蓋的錨點，則觸發 Detached 卸載。
  - 若 `api snapshot` 無 ratio 欄位或查詢失敗（舊版 herdr），跳過比例檢查，僅保證數量（2 pane）。
  - `start_agent` 的既有 `HERDR_PANE_ID == pane_id` 延後啟動保留，但調整為：Detached 模式下不再需要延後，因為呼叫者已脫離；同步模式下保留延後以處理 caller 即為目標 pane 的情況。
  - 修正 `TAB3_COUNT` 誤用 `TAB2_PANES` 的 bug，改為正確基於 `TAB3_PANES` 計算；Tab 3 的 `ensure_tab_pane_count "$TAB3" 1` 條件由 `if $RESET` 改為「若 pane 數量 != 1 則收斂」（無論是否帶 `--reset` 皆處理），並同樣納入呼叫者脫離檢查。
- **理由**：自毀風險不限於 Tab 2，Tab 1 右 pane 的比例修正關閉與多餘 pane 收斂、Tab 3 多餘 pane 的關閉同樣可能命中呼叫者。統一決策點避免遺漏；舊版相容避免因 snapshot 缺失而誤判。
- **替代方案**：
  - 僅修 Tab 2，其他 tab 保持現狀 → 遺留相同類型的自毀隱患，不符合「盤整整個 script」要求。
  - Tab 3 僅在 `--reset` 時收斂 → 與 Spec「無論是否帶 --reset 皆處理」的明確語意不一致，保留含糊。
- **驗證**：`grep -n TAB3_COUNT scripts/init-workspace.sh` 顯示已修正為基於 `TAB3_PANES`；在 Tab 3 手動 `pane split` 出 3 pane 後執行腳本（帶與不帶 `--reset` 皆測），最終收斂為 1 pane；`herdr api snapshot` 對 Tab 1 回報 0.666±0.05（若有欄位），且 `herdr agent list` 中 `opencode-left` 與 `codex-right` 各僅一個。

### 決策 4：錯誤處理、前置檢查與可觀測性強化

- **內容**：
  - 前置檢查順序：`herdr` 二進位可用性（直接檢查 `HERDR_BIN` 與 PATH，無需暴露 `HERDR_BIN_PATH` 變數名於 Spec）→ `HERDR_ENV` 警告（非致命）→ workspace 推斷（`HERDR_WORKSPACE_ID` > `workspace list focused` > 首個 workspace），每步失敗給出明確錯誤與 `fix` 提示。
  - `herdr_json()` 新增超時與錯誤回退：以 `timeout 3`（若可用，否則後台 watchdog）包裹 `herdr` 命令，若超時或輸出非 JSON 則記錄警告並重試一次，仍失敗則視關鍵性決定：workspace 推斷失敗則以非零退出，pane 操作失敗則繼續下一 tab。
  - 所有 `pane split` / `pane close` / `pane run` / `agent start` / `plugin pane open` 失敗皆輸出 `警告:` 前綴至 stderr，重試策略為等待 pane 就緒（最多 5 秒，每 0.3 秒檢查）後重試一次，仍失敗則不中斷其他 tab 重建。
  - 部分失敗的最終狀態：若關鍵佈局（tab 數量、Tab 2 的 3 pane 基本結構）未能達成，腳本以非零退出碼或在最終摘要中以 `警告: 未完整復原` 明確標示，而非返回 0 顯示 `✅ 完成`。
  - Dry-run 模式：僅執行唯讀查詢（`workspace list` / `pane list` / `tab list` / `api snapshot` / `plugin list`），不執行任何 `tab create`/`pane split`/`pane close`/`agent start`/`pane run`，當 `is_caller_in_danger` 為 true 時輸出 `[dry-run] 將卸載至背景: ... --internal-detached` 預覽；dry-run 的預覽輸出優先於 agent 靜默模式的空輸出（即 agent pane 內 `init-workspace.sh --dry-run` 仍輸出預覽至日誌或 stderr）。
  - 日誌併發：Detached 與 agent 靜默日誌皆以 `/tmp/init-workspace-detached-<pid>.log` 與 `/tmp/init-workspace-agent-<timestamp>.log` 含 PID/時間戳命名，避免併發覆蓋。
  - 最終輸出 `herdr pane list --workspace "$WORKSPACE"` 與 `api snapshot` 的精簡摘要，便於手動驗證；整體語言統一為「呼叫者脫離（Detached 卸載）」，首次出現時括號註明。
- **理由**：當前腳本在 `herdr` 不可用時僅輸出警告，部分失敗被 `|| true` 掩蓋，dry-run 與 agent 靜默的優先順序未定義，且日誌併發會覆蓋。統一錯誤分類與可觀測性使腳本可被信任為單一修復入口。
- **替代方案**：引入結構化日誌（JSON）→ 過度設計，人類可讀的 stderr 與快照已足夠；無鎖後寫勝出 → 無法保證交錯時不互刪新 pane，故不採用，改以 `flock` 序列化為必要方案。
- **驗證**：模擬 `HERDR_BIN` 不可用時報錯退出 1；`herdr` hang 時 `timeout` 生效並重試；`pane split` 失敗後重試並繼續其他 tab；在 agent pane 內 `init-workspace.sh --dry-run` 仍可見預覽；併發執行兩次後日誌不覆蓋且最終快照一致。

## Risks / Trade-offs

- **[Risk] `setsid` 背景任務在容器內被語意不清的 Herdr pane 生命週期下被終止** → Mitigation：`setsid` 僅切斷 session，不依賴 Herdr 的 pane 關閉是否發送信號；Detached 任務為短生命週期（<10 秒），提供獨立日誌供排查；設計中明確 pane close 的危險判斷涵蓋關閉與內容覆蓋兩類，不依賴精確的信號語意。
- **[Risk] Detached 環境變數繼承洩漏至新創 pane** → Mitigation：`_INIT_WORKSPACE_DETACHED` 僅在 Detached 子進程內設定，且以 `env -u` 或不在新 pane 環境中傳播方式隔離；新創 pane 的落盤環境不含該變數，避免後續在新 pane 再次觸發時誤判已脫離。
- **[Risk] `sleep` 時序與 pty 依賴** → Mitigation：不依賴固定的 `sleep 0.3` 保證返回，Detached 實例以 `exec "$0" --internal-detached ...` 立即接管，原呼叫者 pane 在輸出追蹤後立即 `exit 0` 釋放，不競爭 pty；Detached 的 stdin/stdout 已重定向至日誌檔，不指向呼叫者 pane 的 pty。
- **[Risk] 並發觸發導致交替關閉對方新建 pane** → Mitigation：以 workspace 級序列化保證一致性：優先使用 `flock /tmp/init-workspace.lock`（阻塞等待，最多 10 秒逾時，逾時則以非零退出並提示重試，不以後寫勝出繞過序列化）；若 `flock` 不可用則退化為原子 `mkdir /tmp/init-workspace.lock.d` 鎖（同樣保證序列化，忙時以輪詢檢查目錄存在與 `sleep 0.2` 等待實現，不依賴 `flock -n`）；鎖忙時後觸發者 SHALL 等待前者完成（而非跳過或交錯），鎖持有期間不交錯 `pane close`/`split`；陳舊鎖僅在能確認持鎖程序已不存在時清理（例如檢查 `mkdir` 鎖內紀錄的 holder PID 是否仍存活，或 `flock` 持有者已釋放），不單以鎖齡判定，避免誤刪仍在進行中的合法重建；每個 `split` 後以實際 `pane list` 校驗，若發現外部干預則記錄警告並繼續；最終快照以數量/label/ratio/內容為準，不校驗 pane_id，確保併發後仍一致；跨 workspace 共用同一 `/tmp/init-workspace.lock` 為預期（單機單 Herdr server），若需隔離可改為 `/tmp/init-workspace-$WORKSPACE.lock`。
- **[Risk] `HERDR_PANE_ID` 缺失時推斷不準確** → Mitigation：保守策略下若無法可靠推斷呼叫者，寧可觸發 Detached 卸載或先建立錨點再關閉，避免「關閉唯一可用 pane 而無處執行」的死鎖；文件註明此為舊版 herdr 的降級路徑，建議升級以獲得精確偵測。
- **[Risk] `herdr` hang 或回傳非 JSON 導致重建卡死** → Mitigation：`herdr_json()` 以 `timeout 3` 包裹並重試一次，關鍵路徑失敗則明確退出，非關鍵則繼續下一 tab；`api snapshot` 缺失時跳過比例檢查。
- **[Risk] Dry-run 與 Detached 的交互誤用（真卸載）** → Mitigation：Dry-run 分支在 `is_caller_in_danger` 為 true 時僅輸出預覽，不執行 `setsid`；`--dry-run` 的唯讀查詢與輸出優先於 agent 靜默，確保預覽可見。
- **[Risk] 信號（SIGTERM/SIGINT/HUP）在 10 秒重建期間終止 Detached 任務** → Mitigation：Detached 任務為短生命週期，通常 <5 秒，且不處理外部信號轉發；若被信號終止，呼叫者 pane 已提示檢查 `/tmp/init-workspace-detached-<pid>.log`，使用者可重試；不為短任務引入 `trap` 複雜度。
- **[Risk] 現有 `--reset` 語意與「Tab 2 一律重建」的潛在混淆** → Mitigation：保留 `--reset` 作為「Tab 1/Tab 3 也強制收斂」的語意，Tab 2 無論是否 `--reset` 皆重建，`usage()` 中明確說明；Tab 3 改為無條件收斂以消除含糊。
- **[Trade-off] 強制重建的冪等性 vs 效能** → 每次重建 Tab 2 約 2-3 秒（含 plugin 啟動），換取「狀態永遠正確」的可預測性；冪等語意明確為數量/label/ratio/內容一致，pane_id 允許變更，避免不必要的「不變」承諾。

## Migration Plan

1. **修改 `scripts/init-workspace.sh`**：實作決策 1-4，包含新增 `detect_caller_pane` / `is_caller_in_danger` / `rebuild_tab2` 等函數、修正 `TAB3_COUNT` bug、強化 `herdr_json` 與錯誤處理、日誌併發命名、dry-run 分支。
2. **本地驗證（依 spec scenario）**：
   - 在 Tab 2 下方 git pane（含錨點 survivor 被內容覆蓋情境）、Tab 2 上方 plugin 衍生 pane、Tab 1 左/右（含比例修正與多餘 pane 收斂）、Tab 3 多 pane 上分別執行 `init-workspace.sh` 與 `init-workspace.sh --dry-run`，比對最終 `tab list` / `pane list` / `api snapshot` / `pane read visible` 是否符合預期。
   - 驗證 `api snapshot` 缺失時的降級（僅保證數量）、`herdr` hang 時的超時重試、部分失敗時的非零退出與警告摘要。
   - 併發驗證：同時在兩個 pane 觸發腳本，最終快照一致且日誌不覆蓋。
   - 參數組合 `--reset` / `--workspace` / `--cwd` / `--no-openspec-auto-open` / `--openspec-tasks-tab 5` / `--help` / `--dry-run` 與 agent pane 靜默。
3. **回滾**：若新邏輯出現問題，可 `git checkout HEAD -- scripts/init-workspace.sh` 回退至舊版，回滾後執行 `bash -n scripts/init-workspace.sh` 與 `herdr tab list` / `pane list` 對比數量不變，確認舊版仍可用；或暫以 `--dry-run` 觀察 Detached 預覽而非實際執行。
4. **部署**：更新 `scripts/init-workspace.sh` 單檔，無需重建 image（腳本在 workspace 掛載路徑，非 image 內），無新增 helper 需打包。

## Open Questions

- `herdr pane list` 是否在未來版本暴露 `pane_pid` 或 `creator_pid` 欄位以精確推斷呼叫者？若有，可簡化 `detect_caller_pane()` 的 fallback 邏輯。
- 並發鎖逾時是否需可配置？目前鎖等待最多 10 秒，超過則後觸發者以非零退出並提示重試（不以後寫勝出繞過序列化），待實際併發頻率回報再調整為可配置的 `--lock-timeout` 參數。

