# Spec Delta — workspace-layout

## MODIFIED Requirements

### Requirement: 以 herdr-core 啟動標準具名背景 terminals

`scripts/init-workspace.sh` SHALL 以於目標 Core 解析之 canonical `--cwd` 所產生的決定性 `--name <role>-<cwd_hash16>`（`<cwd_hash16>` 為 canonical `--cwd` SHA-256 前 16 碼，最長 28 字元）透過 `hc run --bg --no-parent --no-notify` 為目標目錄啟動 6 個標準背景 terminals，並附上 `managed_by=init-workspace`、`role=<role>`、`workspace_cwd=<cwd>`、`herdr.seen=0` 與 `herdr.title=<pane-label>` labels。

#### Scenario: 首次執行建立全部 6 個具名 terminal

- **WHEN** `hc server` 已就緒且目標機器/session 目前無屬於 `/workspaces/demo` 的受管 terminal 亦無佔用目標 `--name` 的衝突 terminal，執行 `./scripts/init-workspace.sh --cwd /workspaces/demo`
- **THEN** `hc ls --all --json` 與 labels 查詢 SHALL 包含對應 `/workspaces/demo` 的 6 個 `state == "live"` 且 `cwd` 皆為 `/workspaces/demo` 的 terminals（名稱為 `<role>-<hash16>`，如 `opencode-<hash16>`、`codex-<hash16>`、`file-viewer-<hash16>`、`openspec-<hash16>`、`git-<hash16>`、`shell-<hash16>`；分別執行 `opencode --auto`、`codex --dangerously-bypass-approvals-and-sandbox`、`herdr-file-viewer`、`herdr-openspec ui`、`tig` 與預設登入 shell），且各筆之 `hc get <address> --json` SHALL 皆包含 `managed_by=init-workspace`、`role=<role>`、`workspace_cwd=/workspaces/demo` 與階段三同步後之 `herdr.*` labels
- **AND** `file-viewer` terminal SHALL 直接讀取 `$XDG_CONFIG_HOME/herdr-file-viewer/config.toml` 設定，無需 `HERDR_PLUGIN_CONFIG_DIR`

#### Scenario: openspec 依目標 cwd 於有限期限內自動開啟 tasks 分頁

- **WHEN** `herdr-openspec` 可用、`OPENSPEC_AUTO_OPEN=true`（預設）時啟動目標 `--cwd` 的 `openspec` terminal
- **THEN** 腳本 SHALL 在目標機器的目標 `--cwd` 目錄透過跨平台 `python3`（不依賴 GNU `timeout`、將 `SIGTERM`→`SIGKILL` 寬限納入同一個絕對單調截止時間）之本機逾時包裝同時套用遠端與本機外層逾時執行 `openspec list --json`（遠端帶 `--on "$MACHINE" --cwd "$CWD" --timeout 5`）由 `changes` 陣列計算 active change 數量
- **AND** 當目標 `--cwd` 存在 active change 時，於單一絕對單調截止時間（`hard_deadline = monotonic_now + 10.0`，傳入每次 `run_with_timeout` 取 `min(hard_deadline, now + 3.0)`，排除 wrapper 啟動漂移）內輪詢 `hc read <address>` 與 `hc keys <address>`，於截止時間到達時送出 `SIGKILL` 並待作業系統回收後返回（若 terminal 已結束或連線失敗則提早中止），開啟第一個 active change 切至 tasks 分頁（預設 `4`，可由 `--openspec-tasks-tab` 或 `OPENSPEC_TASKS_TAB` 覆蓋）；若導覽逾時或失敗 SHALL 標記部分失敗、繼續建立其餘 terminals 並釋放鎖
- **AND** 當目標 `--cwd` 無 active change（即使呼叫目錄有）或指定 `--no-openspec-auto-open` 時 SHALL 停於 list view

#### Scenario: 單一工具缺失時降級而不中斷其餘 terminal

- **WHEN** 目標機器環境缺少部分工具（例如未安裝 `codex`、`herdr-file-viewer`、`herdr-openspec` 或 `tig`）時執行腳本
- **THEN** 腳本 SHALL 經由目標 Core（`hc exec --cwd "$CWD"`，遠端帶 `--on` 並包外層本機逾時）在與 `hc run` 相同的 Core 環境下將各工具正規化為經驗證的可執行絕對路徑並以完整結構化 JSON 區分「工具不存在」與「整次探測失敗」（探測失敗須於清除舊 terminals 前中止）；已解析工具 SHALL 以絕對路徑交給 `hc run`，預設 `shell` 項目 SHALL 以無 argv 的 `hc run` 啟動以套用 Core 預設 shell 設定，缺失工具則輸出警告並略過（或降級為空 shell）且其餘可用 terminals SHALL 正常建立
