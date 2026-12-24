# Spec Delta — git-igitt-integration

## REMOVED Requirements

### Requirement: 選取游標採用整列綠底白字樣式
**Reason**: `git-igitt` 與 `git-graph` 已移除，改用 Debian 官方 `tig` 作為 git TUI；不再維護基於 `git-igitt` 原始碼的 patch（`git-igitt-delta.patch`）與客製高亮邏輯。
**Migration**: `git` pane 改以 `tig` 啟動，使用 `tig` 內建的主題與選取樣式；如需客製外觀請改用 `~/.tigrc`。

### Requirement: 預設啟用 branch list
**Reason**: 專屬於 `git-igitt` 的 `App::show_branches = true` 預設值與 `B` 鍵切換邏輯已隨工具移除而不再適用。
**Migration**: 使用 `tig` 的 `refs` / `status` / `log` 視圖（`tig refs`、`tig status`）；`tig` 無 `branches` 子命令，請改用 `tig refs` 瀏覽分支。

### Requirement: branch list 預設可透過設定持久化覆蓋
**Reason**: `XDG_CONFIG_HOME/git-graph/config.toml`（容器內 `/opt/git-graph/config.toml`）的 `show_branches` 持久化機制依賴 `git-igitt`，已隨工具鏈移除。
**Migration**: 移除 `/opt/git-graph` 設定目錄；如需 `tig` 持久化設定請改用 `~/.tigrc` 或 `/etc/tigrc`。

### Requirement: 與既有 delta 整合相容
**Reason**: `git-igitt-delta.patch` 中與 `delta` 渲染（`DeltaDiffCache` / `[delta]` 標記）整合的 patch 已隨 `git-igitt` 建置 stage 移除，不再需要合併兩組 patch 並通過 `cargo build --features git2/vendored-libgit2`。
**Migration**: `tig` 可透過 `~/.tigrc` 與全域 `core.pager = delta` 共存，沿用本專案既有 `delta` 全域 Git pager 設定；本專案不再於映像檔中合併 delta 與 git-igitt 邏輯，具體行為以目標映像實測 `tig` 文件為準。

### Requirement: PageUp / PageDown 以頁為單位翻頁
**Reason**: 為 `git-igitt` 各 panel / dialog 實作的 `PageUp`/`PageDown` 翻頁（`viewport_heights`、`page_height`、`DEFAULT_PAGE_SIZE` 等）已隨工具移除；`tig` 自帶分頁與捲動能力。
**Migration**: 使用 `tig` 內建的 `PageUp`/`PageDown`、`j/k`、`g/G` 等鍵位；移除 `src/app.rs` / `src/ui.rs` 相關翻頁 patch。
