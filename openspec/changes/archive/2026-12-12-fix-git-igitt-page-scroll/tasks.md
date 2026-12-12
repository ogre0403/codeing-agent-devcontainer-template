# Tasks

## 1. 現況盤點與可重現基線

- [x] 1.1 解壓並檢視 `git-igitt v0.2.1` 原始碼與現行 `patch/git-igitt-delta.patch`，確認 `grep -rn "PageDown\|PageUp" src/` 為 0 且 `src/main.rs` 的 `match event.code` 僅處理 `Up/Down/Home/End` 而無翻頁，完成基線紀錄，驗證方式：`grep -c Page src/main.rs` 回傳 0 且 `grep -n "KeyCode::Up" src/main.rs` 顯示既有分支
- [x] 1.2 在本地以 `patch -p1 --dry-run -d /tmp/git-igitt < patch/git-igitt-delta.patch` 驗證既有 patch 可乾淨套用，並記錄 `cargo check` 基線可建置，驗證方式：dry-run 回傳 0 且 `cargo check --locked --features git2/vendored-libgit2` 成功

## 2. App 層翻頁邏輯與視窗高度追蹤

- [x] 2.1 在 `src/app.rs` 新增 `ViewportHeights` 結構與 `App` 欄位（或等價欄位組 `last_heights: ViewportHeights`），定義常數 `DEFAULT_PAGE_SIZE: u16 = 20` 與 `PAGE_OVERLAP: u16 = 2`，驗證方式：`grep -n "viewport_heights\|DEFAULT_PAGE_SIZE" src/app.rs` 命中且 `cargo check` 通過
- [x] 2.2 實作 `App::on_page_down(page_height: u16)` 與 `App::on_page_up(page_height: u16)`，依 `ActiveView` 分派至 `Graph(move_selection)` / `Branches/Files/Models(fwd/bwd)` / `Diff/Commit/Help(scroll)`，對無高度情況回落至 `DEFAULT_PAGE_SIZE`，驗證方式：單元測試或手動 `grep -n "on_page_down\|on_page_up" src/app.rs` 顯示兩方法且各 `ActiveView::*` 分支完整，`cargo test` 或 `cargo check` 通過
- [x] 2.3 在 `src/ui.rs` 各 `draw_*`（`draw_graph`、`draw_branches`、`draw_commit`、`draw_files`、`draw_diff`、`draw_models`、`draw_help`、`draw_open_repo`）中回寫可見高度至 `App`/`FileDialog`，例如 `app.viewport_heights.graph = inner_area.height`，並提供 `viewport_height_for(&self, view)` 輔助方法，驗證方式：`grep -n "viewport_heights" src/ui.rs` 顯示多處寫入且高度來源為 `target`/`inner_area.height`

## 3. 主事件迴圈與對話框鍵綁定

- [x] 3.1 在 `src/main.rs` 主事件迴圈的 `match event.code` 中，緊鄰 `Up/Down/Home/End` 新增 `KeyCode::PageDown` / `KeyCode::PageUp` 分支，呼叫 `app.on_page_down(ph)` / `app.on_page_up(ph)` 並依回傳 `(reload_diffs, reload_file)` 更新狀態，維持與 `Up/Down` 相同的 `reset_scroll` 語意，驗證方式：`grep -n "PageDown\|PageUp" src/main.rs` 至少各 1 命中且 `cargo check` 通過
- [x] 3.2 在 `src/dialogs.rs` 新增 `FileDialog::on_page_down/up`（或 `fwd/bwd(page)` 包裝）與 `viewport_height` 欄位，並在 `src/main.rs` 的 `FileDialog` 事件迴圈中新增 `PageDown/PageUp` 分支，驗證方式：`grep -n "PageDown\|on_page" src/dialogs.rs src/main.rs` 顯示對話框翻頁路徑且 `cargo check` 通過
- [x] 3.3 在 `src/ui.rs:draw_help` 的 `Navigate/select` 區塊新增 `PageUp/PageDown  Flip page` 說明列，位置與 `Shift+Up/Down`、`Home/End` 並列，驗證方式：`grep -n "PageUp\|PageDown" src/ui.rs` 命中且 Help 渲染寬度未溢位

## 4. Patch 組織與容器建置驗證

- [x] 4.1 以 `git diff` 對 `v0.2.1` 原始碼產生合併後 `patch/git-igitt-delta.patch`（或增量 `git-igitt-page.patch` 並同步 `agent/Dockerfile` 的 `COPY`/`patch -p1` 行），執行 `patch -p1 --dry-run -d /tmp/git-igitt < patch/...` 與 `git apply --check` 無衝突，驗證方式：dry-run 與 check 皆回傳 0
- [x] 4.2 更新 `agent/Dockerfile` 若採拆檔則新增對應 `COPY` 與 `patch -p1` 行，否則僅確認單檔 `COPY patch/git-igitt-delta.patch` 行仍正確，執行 `cargo update -p libgit2-sys` 後 `cargo build --release --locked --features git2/vendored-libgit2` 可建置，驗證方式：`grep -n "git-igitt.*patch" agent/Dockerfile` 顯示正確順序且 `docker build` 或本地 `cargo build` 成功
- [x] 4.3 容器層驗證：建置產物 `git-igitt --help` 可執行，`ldd` 無缺失依賴，驗證方式：`docker run --rm <image> git-igitt --help` 或本地二進位可執行

## 5. 整合與回歸驗證

- [x] 5.1 透過 `./scripts/init-workspace.sh` 重建 Herdr 三欄佈局，於 Tab 2 下方 pane 啟動 `git-igitt`，驗證各視圖翻頁：Graph/Branches/Files 以頁移動選取，Diff/Commit/Help 以頁滾動，且到頂/到底可夾制，驗證方式：`herdr pane read --source visible` 觀察選取移動且長內容可快速翻頁，非僅逐行移動
- [x] 5.2 回歸既有快捷鍵：驗證 `Up/Down`、`Shift+Up/Down`（10 步）、`Home/End`、`Ctrl+Left/Right`（水平）、`B`/`L`/`Tab`/`Enter` 等仍正常，`delta` 全螢幕 Diff 的 `[delta]` 標記與 `ensure_delta_diff` 仍生效，驗證方式：逐鍵手動操作且 `git-igitt` 無崩潰，`delta --version` 存在時標題含 `[delta]`
- [x] 5.3 邊界與非彩色驗證：以窄視窗（`< 80 cols`）與 `git-igitt --color never` 啟動，確認翻頁不崩潰、無 ANSI 背景外洩，且首輪翻頁（高度尚未快取）仍依回落值產生位移，驗證方式：窄窗與 never 模式下 `PageDown/PageUp` 仍可作用且無 panic
