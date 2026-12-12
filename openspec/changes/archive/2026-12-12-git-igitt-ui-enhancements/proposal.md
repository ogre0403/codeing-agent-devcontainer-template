# Proposal

## Why

`git-igitt` 是本專案 Tab 2 下方 pane 的預設 Git 視覺化工具，使用者長時間透過它瀏覽 Graph、Branches、Commit、Files 與 Diff。現有上游版本有兩個 UX 缺口：(1) 選取指標僅以底線（`Modifier::UNDERLINED`）呈現，在小字級終端機與高對比主題下難以一眼辨識目前選取列；(2) Branch list 預設隱藏（`show_branches: false`），每次啟動都需手動按 `B` 展開，與本專案「預設三欄佈局可直接瀏覽分支」的工作流衝突。此外，上游並未提供任何設定檔或 CLI 旗標來持久化 `show_branches`，需由下游自行補強。

## What Changes

- **選取游標樣式重製**：將 `src/ui.rs` 與所有 widget（`graph_view`, `branches_view`, `files_view`, `commit_view`, `models_view`, `dialogs/open_repo`）的 `highlight_style` 從 `Modifier::UNDERLINED` 改為整列綠底白字（`bg Green + fg White`），移除底線，確保選取列在任意 panel 中皆以同一視覺語言呈現。
- **Branch list 預設展開**：將 `App::new()` 的 `show_branches` 預設值改為 `true`，使啟動即顯示左側 25 寬度的 Branches 欄；保留 `B` 鍵切換能力。
- **設定檔可覆蓋機制（可選，待設計階段定案）**：調查結果顯示上游既無 CLI 旗標也無持久化設定檔可控制 `show_branches`。本 change 規劃新增最小可行的設定來源擇一：(a) 環境變數 `GIT_IGITT_SHOW_BRANCHES`，(b) `XDG_CONFIG_HOME/git-graph/config.toml` 新增欄位，或 (c) 僅硬編碼預設 `true`。設計階段需評估與現有 `gleisbau` 設定體系的整合成本，選定其一並實現在 `env_from_args` → `App::new` 的初始化鏈路上。
- **既有 delta 整合維持相容**：現有 `patch/git-igitt-delta.patch` 已實作 fullscreen Diff 以 `delta` 渲染，本 change 的新 patch 需與之合併（或產生 `git-igitt-ui.patch` 增量 patch），確保 `agent/Dockerfile` 的 `patch -p1 < ...` 鏈仍可套用。

## Capabilities

### New Capabilities

- `git-igitt-integration`: 規範本專案對 `git-igitt` 的下游客製化行為，包含選取游標樣式、branch list 預設可見性、可選的持久化設定來源，以及與 `delta` 整合的相容性。此 capability 可作為未來所有 git-igitt 相關 patch 的擁有者。

### Modified Capabilities

- （無）— 不修改現有 `workspace-layout` / `container-*` 等 capability 的 REQUIREMENT，僅新增一個獨立 capability。

## Impact

- **受影響程式碼**：`patch/git-igitt-delta.patch`（或新增 `patch/git-igitt-ui.patch`）、`agent/Dockerfile` 的 patch 套用段、`docker-bake.hcl`（若新增版本 pin）、`config/`（若新增 XDG 設定檔範本）。
- **相依**：上游 `git-bahn/git-igitt v0.2.1`、`gleisbau 0.7.3`、`ratatui` style API、`delta`（既有）。
- **相容性**：純 UI 變更，無 API 破壞；`B` 鍵行為不變，僅預設值翻轉。
- **風險**：綠底白字在極少數終端主題下可讀性需驗證；若選方案 (b) 需確保 `XDG_CONFIG_HOME=/opt` 的容器路徑與 host volume 同步。
