# Design

## Context

`git-igitt v0.2.1` 的鍵盤處理集中於 `src/main.rs` 的 `next_event` / `match event.code` 分派，而滾動/選取邏輯分散於 `src/app.rs` 的 `on_up` / `on_down` / `on_left` / `on_right` 等方法與各 widget 的狀態物件（`GraphViewState::offset/selected`、`StatefulList::state.selected`、`DiffViewInfo::scroll`、`CommitViewInfo::scroll`、`ActiveView::Help(u16)`）。現狀僅支援單步（1）與快進（`Shift`+10）以及 `Home/End`，未處理 `KeyCode::PageDown` / `PageUp`，因此落入 `_ => {}` 無作用。`FileDialog`（`src/dialogs.rs`）同樣僅有 `on_up/down`。本次設計需補齊翻頁鍵，並解決「頁大小由何決定」的核心問題：翻頁需與可見區域高度一致，否則僅為固定步長的快進。

## Goals / Non-Goals

**Goals:**
- 使 `PageDown` / `PageUp` 在所有可操作檢視（Graph / Branches / Files / Diff / Commit / Help / Models / Open Repository Dialog）中皆可產生可見的一頁位移。
- 實作視窗高度感知的翻頁：優先使用實際渲染高度，缺席時回落至合理預設，首輪翻頁亦不應無作用。
- 維持與既有 `delta` 渲染、綠底白字、branch 顯示等改動的相容性，patch 可乾淨套用且可建置。
- 更新 Help 說明，使使用者可發現新快捷鍵。

**Non-Goals:**
- 不改動 `gleisbau` 上游或 `git-graph` 佈局計算。
- 不為水平翻頁（`PageLeft/Right` 概念）新增按鍵，水平仍由 `Ctrl+Left/Right` 處理。
- 不引入滑鼠滾輪或觸控支援。
- 不為每種檢視提供可設定頁大小的設定檔，頁大小一律由視窗高度推導或預設回落。

## Decisions

### 1. 以視窗高度推導頁大小，而非固定常數

- **決策**：在 `App` 新增欄位 `viewport_heights`（例如 `struct ViewportHeights { graph, branches, commit, files, diff, help, models, dialog }` 或單一 `HashMap`），於 `src/ui.rs` 各 `draw_*` 進入時記錄 `target.height`（或 `inner_area.height`）至 `App`。翻頁時 `on_page_down/up` 依 `active_view` 讀取對應高度，計算 `page_height = height.saturating_sub(OVERLAP).max(1)`（`OVERLAP` 建議 2，保留上下文可讀性），再作為步長。無高度紀錄時回落至 `DEFAULT_PAGE_SIZE = 20`。
- **理由**：固定 10/20 與實際視窗（可能為全螢幕大窗或分割小窗）不符，使用者期待「一頁」即當前可見範圍。記錄高度成本低，且 `draw` 每幀皆可更新，確保全螢幕切換與分割變化即時反映。`OVERLAP=2` 屬常見翻頁慣例，避免整頁切換時上下文全失。
- **替代方案**：
  - (a) 純固定步長 20：否決，簡單但在窄/高視窗下體驗差，且不符合「page」的語意。
  - (b) 直接在 `app.rs` 取得終端尺寸 `crossterm::terminal::size()`：否決，終端尺寸不等於 panel 尺寸（多欄佈局、全螢幕差異大）。
  - (c) 由 `ui::draw` 回傳高度並在 `main.rs` 閉包中捕捉傳遞：否決，需改動事件迴圈結構，增加耦合。

### 2. 新增 `on_page_down` / `on_page_up` 方法，複用既有移動原語

- **決策**：在 `src/app.rs` 新增兩方法 `on_page_down(&mut self, page_height: u16) -> Result<(bool,bool),String>` 與 `on_page_up`，內部依 `ActiveView` 分派：
  - `Graph`：`graph_state.move_selection(page as usize, down)`，回傳 `(true,false)` 以觸發 diff reload。
  - `Branches`：`graph_state.branches.fwd/bwd(page as usize)`。
  - `Files`：`commit_state.content.diffs.fwd/bwd(page)` 並回傳 `Ok((false, changed))`，由 `main.rs` 依回傳決定 `reload_file`。
  - `Commit`：`commit_state.content.scroll = scroll.saturating_add/sub(page)`。
  - `Diff`：`diff_state.content.scroll.0 = scroll.0.saturating_add/sub(page)`。
  - `Help`：更新 `ActiveView::Help(scroll +/- page)`。
  - `Models`：`models_state.fwd/bwd(page)`。
  - `Search` 等無翻頁意義的檢視：no-op 回傳 `(false,false)`。
  邏輯重用現有 `move_selection` / `fwd/bwd` / `saturating_*`，不重實作邊界夾制。
- **理由**：與 `on_up/down` 對稱，易於審查與測試；回傳值沿用既有 `(reload_diffs, reload_file)` 契約，避免 `main.rs` 需特殊處理。
- **替代方案**：在 `main.rs` 直接計算步長並內聯改狀態：否決，違反關注點分離且重複 `match active_view`。

### 3. 在 `main.rs` 與 `FileDialog` 事件分派中掛接翻頁鍵

- **決策**：
  - 主迴圈：緊鄰 `KeyCode::Home/End/Up/Down` 新增 `KeyCode::PageDown => { let ph = app.viewport_height_for_active(); let (rd, rf) = app.on_page_down(ph)?; reload_diffs=rd; reload_file=rf; }` 與 `PageUp` 對稱。`reset_scroll` 行為與 `Up/Down` 一致（翻頁不重置 diff scroll 除非切換 commit）。
  - 對話框迴圈：`FileDialog` 新增 `on_page_down/up(&mut self, page_height: u16)`（或 `fwd/bwd(page)` 包裝），並在 `draw_open_repo` 中記錄高度，事件分派增加 `PageDown/PageUp` 分支。
  - `Shift+PageDown` 可選視為同頁或加倍，但本 change 先實作無修飾的 Page 鍵，`Shift` 組合保持未處理（落入預設），後續可擴充。
- **理由**：集中於 `main.rs` 的 `match event.code` 為既有鍵盤擴充的唯一入口，與 `Up/Down` 並列最易對照。`FileDialog` 需獨立處理因其有獨立的 `next_event` 迴圈。
- **替代方案**：將翻頁邏輯置於 `ui.rs` 的 `draw` 閉包內攔截事件：否決，`draw` 應為純渲染。

### 4. Open Repository 與 Models 的高度來源

- **決策**：`FileDialog` 新增 `viewport_height: u16` 欄位，同樣在 `draw_open_repo` 中寫入 `chunks[1].height`。`Models` 高度來自 `draw_models` 的 `target.height`。首輪高度為 0 時回落至預設。
- **理由**：保持與主 `App` 相同的「渲染時記錄、事件時取用」模式，統一心智模型。
- **替代方案**：為 `FileDialog` 每次動態查詢終端尺寸：否決，同決策 1。

### 5. Patch 組織與相容性

- **決策**：變更以增量 `patch` 形式合併至現行 `patch/git-igitt-delta.patch`（單檔），或若需保留可追溯性則產生 `patch/git-igitt-page-scroll.patch` 並在 `agent/Dockerfile` 中依次 `patch -p1` 兩檔。優先單檔合併，減少 Dockerfile 變更點。
- **理由**：與既有 `delta` + `UI` 合併策略一致，單檔最少改動且 CI 快取友好。拆檔僅當 review 要求可獨立 revert 時採用。
- **替代方案**：Fork 上游並以分支維護：否決，團隊既定工作流以 patch 為主。

### 6. Help 文字與可發現性

- **決策**：於 `src/ui.rs:draw_help` 的 `Navigate/select` 區塊新增 `PageUp/PageDown Flipping by page` 說明，置於 `Shift+Up/Down Fast` 與 `Home/End` 之間，保持既有排版寬度。
- **理由**：翻頁屬導覽類快捷鍵，使用者會在 Help 中尋找；與既有文字並列可避免散落。
- **替代方案**：僅在 README 提及：否決，TUI 內說明才是主要發現路徑。

## Risks / Trade-offs

- **首輪翻頁高度為 0 的回落不精準 → 緩解**：回落預設 20 雖非滿頁，但已遠優於無作用，且下一幀後即有真實高度，接續翻頁即精準。此為漸進式修正，可接受。
- **視窗高度與選取步長的單位不一致（Graph 以 commit 數計，高度以行數計）→ 緩解**：`Graph` 的 `indices` 與 `graph_lines` 非 1:1（一個 commit 可能展開多行），但使用者主觀頁大小仍以「行」為感知，沿用行高作為 commit 步長在多行 commit 上屬近似合理；若後續觀測偏差大，可改為以 `indices` 單位的頁大小（較複雜，延後）。
- **與 `Shift+PageDown` 組合未定義 → 緩解**：本 change 不處理修飾組合，落入 `_ => {}` 僅不作用，不崩潰；後續可視回報擴充為加倍頁或無視修飾。
- **與 `delta` 快取共存 → 緩解**：翻頁僅改 `scroll`，不觸發 `ensure_delta_diff` 重繪；`delta` 快取以 `width/context_lines` 為 key，與垂直滾動正交，無衝突。
- **Docker 建置時 patch 衝突 → 緩解**：新增變更位於 `app.rs/main.rs/ui.rs/dialogs.rs` 與既有 `delta` 的 `src/ui.rs:draw_diff` delta 分支不同段落，`git diff` 行號重疊風險低；合併後執行 `patch --dry-run` 與 `cargo build` 驗證。

## Migration Plan

1. 於 `v0.2.1` 原始碼上實作 `App::viewport_heights`、各 `draw_*` 高度回寫、`on_page_down/up` 與 `main.rs` / `dialogs.rs` 鍵綁定，本地 `cargo build --release --locked --features git2/vendored-libgit2` 驗證可建置。
2. 以 `git diff` 產生合併後 patch（或增量 patch），執行 `patch -p1 --dry-run -d /tmp/git-igitt < patch/git-igitt-delta.patch` 與 `git apply --check` 驗證無衝突。
3. 更新 `agent/Dockerfile` 若採拆檔（否則僅更新單檔內容），執行容器建置驗證：`docker buildx bake` 的 `git-tools-builder` 階段成功且 `git-igitt --help` 可執行。
4. 透過 `./scripts/init-workspace.sh` 重建 Herdr workspace，於 Tab 2 下方 pane 啟動 `git-igitt`，在各視圖驗證：`PageDown/PageUp` 可翻頁、`Shift+Up/Down`/`Home`/`End`/`Up/Down` 仍正常、Help 含翻頁說明、`delta` 全螢幕 Diff 仍可滾動。
5. 回滾：`git revert` patch 變更或回退 image tag，無需資料遷移。

## Open Questions

- `OVERLAP` 與 `DEFAULT_PAGE_SIZE` 的數值是否需設為可設定（例如 2 與 20）或直接硬編碼？此不影響 spec 行為描述，屬實作常數，預設硬編碼即可，後續若有回報再參數化。
- `Graph` 的頁步長是否需以 `indices.len()` 為單位而非 `graph_lines.len()` 行數？前者為 commit 數更符合語意，但需額外對映；先以行高近似，若使用者反映再調整。
