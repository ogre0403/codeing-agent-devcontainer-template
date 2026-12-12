# Design

## Context

`git-igitt v0.2.1` 上游原始碼中，選取列的視覺樣式在 `src/ui.rs` 的 5 處 `highlight_style(Style::default().add_modifier(Modifier::UNDERLINED))` 與 4 個自定義 widget（`graph_view`, `branches_view`, `files_view`, `commit_view`）的 `buf.set_style(area, highlight_style)` 組合下以「前置符號 `> ` + 底線」呈現。`show_branches` 則在 `src/app.rs:App::new()` 硬編碼為 `false`，無任何持久化途徑（`gleisbau::config` 僅管理 branching model，`AppSettings` 僅含 `tab_spaces`）。現有下游 patch `patch/git-igitt-delta.patch` 已追加 `delta` 渲染（`DeltaDiffCache`、`ensure_delta_diff`、`render_with_delta`），建置流程在 `agent/Dockerfile` 的 `git-tools-builder` 階段以 `patch -p1 -d /tmp/git-igitt < delta.patch` 套用後 `cargo build`。本設計需在不破壞既有 delta 鏈的前提下，引入游標樣式與 branch 可見性的變更，並回答「是否有現成設定檔可用」— 經調查答案為否，需新增最小機制。

## Goals / Non-Goals

**Goals:**
- 將所有選取情境的視覺回饋統一為「整列綠底白字」，在彩色模式下可被一眼辨識，且與現有 Graph 文字色彩（branch 顏色）不混淆。
- 使 `git-igitt` 啟動即顯示 Branch list（預設 `true`），同時保留 `B` 鍵切換與未來可持久化覆蓋的能力。
- 產出的 patch 在下游建置鏈中與 `delta` patch 可合併、可獨立驗證，且不依賴上游合併。
- 依 `XDG_CONFIG_HOME=/opt` 的容器約定，提供可選的設定檔或環境變數覆蓋路徑，與 `gleisbau` 的 `models/` 目錄隔離。

**Non-Goals:**
- 不改動 `gleisbau` 上游 crate 的 API 或資料結構。
- 不引入新的可視主題系統或多色 cursor 主題切換（僅單一綠底白字）。
- 不改變 `secondary_selected`（`Ctrl+Up/Down` 的 `#` 符號）的既有語意，僅統一其 highlight 樣式。
- 不為 `show_branches` 提供 per-repo（`.git/git-graph.toml`）覆蓋，僅支援全域（XDG config 或 env）。

## Decisions

### 1. 游標樣式：`bg Green + fg White` 取代 `UNDERLINED`

- **決策**：將 `src/ui.rs` 中 5 處條件分支 `if color { list.highlight_style(Style::default().add_modifier(UNDERLINED)) }` 全改為 `Style::default().bg(Color::Green).fg(Color::White)`（必要時加 `add_modifier(BOLD)` 提升可讀性）。對應的 4 個 widget 渲染端（`graph_view.rs:281`、`branches_view.rs:264`、`files_view.rs:213`、`commit_view.rs` 的 `set_style(area, highlight_style)`）無需改邏輯，僅 `highlight_style` 的輸入改變即可。
- **理由**：`ratatui::style::Color::Green` 為 8 色 ANSI，終端相容性最高；白字在綠底上 WCAG 對比充足，且與既有 `LightGreen`/`LightRed` 差異文字前景色形成區隔。
- **替代方案**：(a) 保留 `>` 符號並僅加背景色 → 否決，綠底本身已足夠，無需額外符號噪音；(b) 使用 `Color::Indexed(22)` 深綠 → 否決，8 色 `Green` 在所有主題下皆可預期；(c) 僅覆蓋 `draw_graph` 而忽略其他 panel → 否決，需求為「整排」一致性。
- **驗證**：以 `cargo run -p git-igitt -- --color always` 在 `kitty`/`tmux`/Herdr pane 中目視確認，且 `color == false` 路徑不輸出背景碼。

### 2. 預設啟用 branch list：硬編碼 `true` + 可選設定覆蓋

- **決策**（三層優先順序，由高至低）：
  1. 環境變數 `GIT_IGITT_SHOW_BRANCHES`（若存在，值為 `0/false/no/off` 解析為 `false`，其餘為 `true`）— 最輕量、與容器 `ENV` 注入友好。
  2. `XDG_CONFIG_HOME/git-graph/config.toml`（實際 `/opt/git-graph/config.toml`）中新增可選鍵 `show_branches = true/false` — 與 `gleisbau` 的 `models/` 目錄同在 `git-graph` XDG 目錄下但獨立檔案（或同檔新增表 `[ui]`）。讀取失敗或缺鍵時回落至下一層。
  3. 硬編碼預設 `true`（`App::new()` 改 `show_branches: true`）— 調查結論：上游無現成設定可用時的最終回落。

  實作上，最小可行先完成 (3) + (1)；(2) 依任務拆分可延後。若只做 (3)，spec 中「持久化覆蓋」章節視為「提供環境變數即滿足」。

- **理由**：環境變數不需改 `gleisbau` 的 `toml` schema，且 `agent/Dockerfile` 已大量使用 `ENV XDG_CONFIG_HOME=/opt` 模式，易於在 `herdr` 或 `init-workspace.sh` 注入；設定檔則提供使用者持久化但需額外 `serde` 解析與錯誤容忍。
- **替代方案**：(a) 僅改 `App::new()` 為 `true` 不加任何覆蓋 → 封閉，無法回退；(b) 直接改 `RepoSettings`（`.git/git-graph.toml`）新增 per-repo 旗標 → 侵入 `gleisbau` 持久化格式，風險高；(c) 新增 CLI 旗標 `--show-branches` → 需改 `clap` 與 `env_from_args`，使用者仍需每次輸入，不符「預設啟用」初衷。
- **初始化鏈**：`env_from_args()` 解析 env/config → `settings` 結構或直接 `bool` → 傳入 `App::new(settings, app_settings)` 或在 `with_graph()` 後覆蓋 `app.show_branches`。避免在 `App::new()` 內直接讀 env 以利測試。

### 3. Patch 組織：合併或並存

- **決策**：產生單一合併後 patch `patch/git-igitt-delta.patch`（含既有 delta + 新增 UI 變更），或拆為 `patch/git-igitt-delta.patch` + `patch/git-igitt-ui.patch` 並在 `agent/Dockerfile` 中順序套用兩次 `patch -p1`。推薦 **合併單檔**，因 `agent/Dockerfile` 的 cache key 與 `COPY patch/*.patch` 行相關，單檔減少 `COPY` 層數且避免順序依賴；拆檔僅當需保留上游 delta 可獨立 revert 時採用。
- **理由**：`cargo update -p libgit2-sys --precise` 已在 Dockerfile 中處理 `libgit2-sys` pin，合併 patch 不影響該行。
- **替代方案**：改用 `git-igitt` fork + 分支維護 → 否決，團隊工作流以 patch 檔為主，fork 增加同步成本。

### 4. 非彩色模式的降級

- **決策**：在 `app.color == false` 時，所有 `highlight_style` 分支直接跳過綠底白字，維持 `Style::default()`。Graph 的文字色彩（branch 顏色 `Color::Indexed(item.color)`）僅在彩色模式下著色，本就符合現行邏輯。
- **理由**：`--color never` 的管道輸出不應含 ANSI 背景碼，避免破壞 `git-igitt | cat`。

## Risks / Trade-offs

- **綠底在淺色終端可讀性降低 → 緩解**：本專案預設為 `Color::Green`（非 `LightGreen`）在淺色背景上已有足夠對比；若回報問題，後續可改為 `Indexed(22)` 深綠或加 `BOLD`，屬單行變更。
- **與 `delta` 的 `true-color=always` 輸出疊加 → 緩解**：`delta` 渲染僅發生在 fullscreen Diff 的 `Paragraph`，與 Graph/Branches 的 `StatefulWidget` 選取樣式無交集；合併 patch 需驗證 `diff_view.rs` 與 `ui.rs:draw_diff` 的 `delta` 快取邏輯未被覆蓋。
- **XDG 設定檔與 volume 同步 → 緩解**：若採設定檔方案，需在 `agent/Dockerfile` `ENV XDG_CONFIG_HOME=/opt` 下確保 `/opt/git-graph/config.toml` 被 `COPY config/git-graph/config.toml` 注入並與 `opencode_config` 等 volume 分離；失敗時回落至 env/預設，不阻塞啟動。
- **上游 `git-igitt` 升級至 v0.3.x 可能重排 `ui.rs` → 緩解**：patch 以 `git-igitt v0.2.1` 為基線，升級時需重新 `diff` 並調整行號；CI 的 `check-pinned-versions.sh` 已 pin `GIT_IGITT_VERSION`，升級屬顯式變更。
- **環境變數在 Herdr pane 的繼承 → 緩解**：Herdr 的 `pane run` 繼承 `XDG_CONFIG_HOME`，但 `ENV` 需在 `herdr.toml` 或 `init-workspace.sh` 顯式 `export`；文件需說明注入點。

## Migration Plan

1. 在 `git-igitt v0.2.1` 原始碼上套用新 UI 變更，本地 `cargo build` 驗證。
2. 更新 `patch/`（合併或並存）與 `agent/Dockerfile` 的 `COPY`/`patch` 行。
3. （若採設定檔）新增 `config/git-graph/config.toml` 範本並在 Dockerfile `COPY` 至 `/opt/git-graph/config.toml`。
4. 本地 `docker buildx bake --var GIT_IGITT_VERSION=0.2.1` 建置 `git-tools-builder`，確認 `git-igitt --help` 可執行。
5. 透過 `./scripts/init-workspace.sh` 重建 Herdr workspace，在 Tab 2 下方 pane 啟動 `git-igitt`，目視確認：啟動即見 Branches 欄、選取列為綠底白字、`B` 可切換、fullscreen Diff 仍顯示 `[delta]`。
6. 回滾策略：`git revert` patch 檔變更或 `docker buildx bake --var GIT_IGITT_VERSION` 回退至上一個 image tag，無需資料遷移。

## Open Questions

- `show_branches` 的最終持久化載體要在本 change 一次到位（env + config.toml），或先僅硬編碼 `true` + env 變數、將 `config.toml` 延至後續 change？此不影響 spec 的行為描述，僅影響任務拆分。
- 綠底白字的精確色值是否需在使用者回報淺色主題問題後改為深綠 `Indexed(22)`，或先提供 `BOLD` 修飾作為保險？可在實作階段以單行切換驗證。

