# git-igitt-integration Specification

## Purpose

規範本專案對 git-igitt 下游建置的客製化整合，涵蓋選取游標視覺樣式、branch list 預設可見性與可選持久化設定，確保開發者在預設 workspace 佈局下可直接瀏覽分支且選取列具備一致的高可視性。

## Requirements

### Requirement: 選取游標採用整列綠底白字樣式

系統 SHALL 將 git-igitt 中所有支援選取的 panel（Graph、Branches、Files、Commit、Models、Open Repository Dialog）的選取列樣式由底線（`Modifier::UNDERLINED`）改為整列綠底白字，且套用範圍需覆蓋該列的完整可用寬度（包含 `set_style(area, highlight_style)` 的整列背景）。

#### Scenario: Graph panel 選取列具備綠底白字

- **WHEN** 使用者在 Graph panel 上下移動選取（`App::graph_state.selected` 變更且 `app.color == true`）
- **THEN** 當前選取列 SHALL 以 `Style { bg: Green, fg: White }` 渲染，整列背景皆為綠色，文字為白色，且不包含底線修飾

#### Scenario: Branch list 選取列與 Graph 一致

- **WHEN** 使用者在 Branches panel 移動選取
- **THEN** 選取列同樣 SHALL 呈現綠底白字，與 Graph panel 視覺一致

#### Scenario: 非彩色模式不套用綠底白字

- **WHEN** `app.color == false`（`--color never` 或 `no-color`）
- **THEN** 系統 SHALL 不套用綠底白字，維持無色彩或最小樣式，避免在 `never` 模式下輸出 ANSI 背景碼

#### Scenario: 全量 panel 覆蓋驗證

- **WHEN** 檢視 `src/ui.rs` 中所有 `highlight_style(...)` 的設定點（`draw_open_repo`、`draw_graph`、`draw_branches`、`draw_commit`、`draw_files`、`draw_models`）以及對應 widget 的 `highlight_style` 應用
- **THEN** 每一處在彩色模式下 SHALL 皆為綠底白字，無任何殘留的 `UNDERLINED` 定義

### Requirement: 預設啟用 branch list

系統 SHALL 將 git-igitt 啟動時的 `App::show_branches` 預設值設為 `true`，使左側 Branches 欄（寬度 25）在非全螢幕且非 `--color never` 的一般模式下預設可見；使用者仍可透過 `B` 鍵呼叫 `toggle_branches()` 在顯示/隱藏間切換。

#### Scenario: 啟動即顯示 branch list

- **WHEN** 使用者以預設參數啟動 `git-igitt`（無額外 CLI 旗標，`App::new()` 初始化）
- **THEN** `show_branches` SHALL 為 `true`，且 `draw()` 中的 `show_branches || active_view == Branches` 分支 SHALL 以 `Constraint::Length(25)` 配置左側欄

#### Scenario: B 鍵仍可切換 branch list

- **WHEN** 使用者在任意可接收 `Char('b')` 的狀態下按 `B`
- **THEN** 系統 SHALL 呼叫 `toggle_branches()` 翻轉 `show_branches`，使 Branches 欄在顯示與隱藏間切換，且下一次啟動仍回歸預設 `true`

#### Scenario: 全螢幕模式不受預設值影響

- **WHEN** 使用者處於 `is_fullscreen == true` 的全螢幕檢視
- **THEN** 畫面 SHALL 僅顯示當前 `active_view` 對應的單一 panel，不因 `show_branches` 預設為 `true` 而額外分割欄位

### Requirement: branch list 預設可透過設定持久化覆蓋

系統 SHALL 提供至少一種持久化機制，讓使用者或本專案的預設設定可在不改程式碼的情況下覆蓋 `show_branches` 的預設值；若以設定檔實作，檔案位置 SHALL 為 `XDG_CONFIG_HOME/git-graph/config.toml`（容器內實為 `/opt/git-graph/config.toml`）或專案約定的等價路徑，且當設定缺席時 SHALL 回落至預設 `true`。

#### Scenario: 設定檔覆蓋為隱藏 branch list

- **WHEN** 設定檔中存在 `show_branches = false`（或等價鍵）且 `env_from_args` / `App::new` 初始化時讀取該值
- **THEN** 啟動後的 `App.show_branches` SHALL 為 `false`，Branches 欄預設隱藏，直到使用者按 `B`

#### Scenario: 缺少設定檔時回落預設顯示

- **WHEN** 設定檔不存在或未包含 `show_branches` 鍵
- **THEN** 系統 SHALL 以 `true` 作為預設，不報錯且不建立額外日誌

#### Scenario: 與現有 gleisbau 設定體系無衝突

- **WHEN** 系統同時載入 `gleisbau::config::create_config` 產生的 `models` 目錄與新增的 `show_branches` 設定
- **THEN** 兩者的檔案路徑與 `toml` 解析 SHALL 互不覆蓋，且任一失敗不影響另一成功載入

### Requirement: 與既有 delta 整合相容

本 change 產生的 patch（新增或合併至 `patch/git-igitt-delta.patch`）SHALL 與既有的 `delta` 渲染功能（`DeltaDiffCache`、`ensure_delta_diff`、`render_with_delta`、Diff panel 標題 `[delta]` 標記）同時可套用；在 `cargo build` 時兩組變更 SHALL 無衝突且 `patch -p1` 皆回傳 0。

#### Scenario: 合併後可建置

- **WHEN** `agent/Dockerfile` 的 `git-tools-builder` 階段依序對解壓後的 `git-igitt` 原始碼套用合併後 patch 並執行 `cargo build --release --locked --features git2/vendored-libgit2`
- **THEN** 建置 SHALL 成功，產物 `/git-tools-install/usr/local/bin/git-igitt` 可執行且 `git-igitt --help` 包含預期輸出

#### Scenario: delta 功能在全螢幕 Diff 仍生效

- **WHEN** 使用者在全螢幕 Diff 檢視（`is_fullscreen && diff_mode == Diff && color`）下瀏覽差異
- **THEN** `ensure_delta_diff(inner_width)` SHALL 仍被呼叫，`[delta]` 標記 SHALL 出現在標題，且回落路徑（delta 未安裝時以 `set_error` 提示）SHALL 保持可用

### Requirement: PageUp / PageDown 以頁為單位翻頁

系統 SHALL 在 `git-igitt` 所有可滾動或可選取的檢視中支援 `PageUp`（`KeyCode::PageUp`）與 `PageDown`（`KeyCode::PageDown`）翻頁，按鍵需以「一頁」為步長移動選取或捲動，且在未取得視窗高度時 SHALL 回落至固定預設頁大小而非無作用。

#### Scenario: Graph panel 按 PageDown 翻頁移動選取

- **WHEN** 使用者在 `ActiveView::Graph` 下按 `PageDown`
- **THEN** 系統 SHALL 以 `page_height`（可見高度減去重疊保留列）為步長向下移動 `graph_state.selected`，並觸發 `reload_diff_message` 與 `selection_changed`，效果等價於連續多次 `Down` 但以頁為單位

#### Scenario: Graph panel 按 PageUp 翻頁移動選取

- **WHEN** 使用者在 `ActiveView::Graph` 下按 `PageUp`
- **THEN** 系統 SHALL 以同樣 `page_height` 為步長向上移動 `graph_state.selected`，至頂時 SHALL 停於 `0` 且不報錯

#### Scenario: Branches / Files / Models 列表以頁為單位翻頁

- **WHEN** 使用者在 `ActiveView::Branches`、`Files` 或 `Models` 下按 `PageDown` / `PageUp`
- **THEN** 系統 SHALL 以 `page_height` 為步長呼叫對應 `StatefulList::fwd/bwd`，選取索引 SHALL 依頁移動；`Files` 的移動 SHALL 經由 `reload_file` 路徑在數毫秒內更新 `Diff` 內容

#### Scenario: Diff panel 以頁為單位垂直滾動

- **WHEN** 使用者在 `ActiveView::Diff` 下按 `PageDown` / `PageUp`
- **THEN** 系統 SHALL 以 `page_height` 增減 `diff_state.content.scroll.0`（垂直滾動軸），且 SHALL 以 `saturating_add/sub` 避免溢位，水平滾動 `scroll.1` 不受影響

#### Scenario: Commit / Help 文字捲動以頁為單位

- **WHEN** 使用者在 `ActiveView::Commit`（`CommitViewInfo.scroll`）或 `ActiveView::Help`（`Help(scroll)`）下按 `PageDown` / `PageUp`
- **THEN** 系統 SHALL 同樣以 `page_height` 增減對應的 `scroll` 值，`Help` 的 `ActiveView::Help(scroll)` 狀態 SHALL 正確更新

#### Scenario: Open Repository 對話框支援翻頁

- **WHEN** 使用者在 `FileDialog`（Open Repository）中按 `PageDown` / `PageUp`
- **THEN** `FileDialog` 的 `state.selected` SHALL 以 `page_height` 為步長移動，且到頂/到底時 SHALL 夾制在合法範圍內

#### Scenario: 無法取得視窗高度時回落至預設頁大小

- **WHEN** 翻頁事件發生時尚無已記錄的視窗高度（例如首次渲染前）
- **THEN** 系統 SHALL 使用固定預設頁大小（如 20 列）作為 `page_height`，確保按鍵仍可產生可見移動而非無作用

#### Scenario: 視窗高度感知與更新

- **WHEN** `ui::draw` 每次渲染時取得各 panel 的可見高度
- **THEN** 系統 SHALL 將高度快取至 `App`（例如 `viewport_heights`）供下一輪翻頁使用，且快取 SHALL 在全螢幕/分割佈局切換時正確更新

#### Scenario: Help 畫面記載翻頁鍵

- **WHEN** 使用者開啟 Help（`F1`/`H`）
- **THEN** Help 文字 SHALL 包含 `PageUp` / `PageDown` 的說明列，且不移除現有 `Up/Down`、`Shift+Up/Down`、`Home/End` 等說明

#### Scenario: 與既有 Up/Down/Shift 行為無衝突

- **WHEN** 使用者仍使用 `Up` / `Down` / `Shift+Up/Down` / `Home` / `End` / `Ctrl+Left/Right`
- **THEN** 既有行為 SHALL 維持不變，翻頁新增分支 SHALL 不影響其 `reload_diffs` / `reload_file` / `reset_scroll` 語意；`PageDown/PageUp` 本身亦 SHALL 遵循與 `Down/Up` 相同語意的 reload 與 scroll 重置規則
