# Proposal

## Why

`git-igitt v0.2.1` 上游與本專案現有 `patch/git-igitt-delta.patch` 皆未處理 `KeyCode::PageDown` / `KeyCode::PageUp`，在 `src/main.rs` 的事件分派中兩者落入 `_ => {}` 無任何作用，導致使用者在 Graph / Branches / Files / Commit / Diff / Help / Open Repository 對話框中按下 PageDown / PageUp 無法翻頁。現有僅支援 `Up/Down`（單步）與 `Shift+Up/Down`（10 步），對於長 commit 列表、大量檔案與長 diff 內容的瀏覽效率不足。此問題在套用 delta 渲染後的全螢幕 Diff 尤為明顯，長 diff 需逐行捲動。需補上與視窗高度一致的翻頁能力。

## What Changes

- **補齊翻頁鍵處理**：在 `src/main.rs` 主事件迴圈與 `FileDialog` 事件迴圈中新增 `KeyCode::PageDown` / `KeyCode::PageUp` 分支，對應呼叫 `App::on_page_down` / `App::on_page_up`（或同等方法）與 `FileDialog::on_page_down/up`，並維持與 `Up/Down` 相同的 `reload_diffs` / `reload_file` / `reset_scroll` 語意。
- **新增視窗高度感知的翻頁邏輯**：在 `src/app.rs` 新增 `on_page_down(page_height)` / `on_page_up(page_height)`，依 `ActiveView` 分派：
  - `Graph` / `Branches` / `Files` / `Models`：以 `page_height`（`viewport_height - overlap`）為步長移動選取（`move_selection` / `StatefulList::fwd/bwd`），觸發必要的 `reload_diff_message`。
  - `Commit` / `Diff` / `Help`：以 `page_height` 增減 `scroll` / `DiffViewInfo.scroll`。
  - 未提供高度時回落至預設頁大小（如 20）避免無作用。
- **視窗高度追蹤**：在 `src/ui.rs` 各 `draw_*` 中計算並回寫 `App` 的 `viewport_heights`（或對應欄位），供下一輪翻頁使用；若無法取得高度則使用回落值。
- **更新說明文件**：在 `src/ui.rs:draw_help` 新增 PageUp/PageDown 說明列，並確保與既有 `Shift+Up/Down`、`Home/End` 說明一致。
- **相容性維護**：變更合併至現有 `patch/git-igitt-delta.patch`（或增量 patch），與 `delta` 渲染、綠底白字、branch 預設顯示等既有改動無衝突，可 `patch -p1 --dry-run` 並可建置。

## Capabilities

### New Capabilities

<!-- 無新增 capability，翻頁屬既有導覽行為的補強 -->

### Modified Capabilities

- `git-igitt-integration`: 新增翻頁（PageDown / PageUp）需求，規範所有可滾動/可選取 panel 的翻頁行為、視窗高度感知與回落策略，以及 Help 說明的同步更新。

## Impact

- **受影響程式碼**：`patch/git-igitt-delta.patch`（新增 `src/app.rs` 的 paging 方法、`src/main.rs` 的事件分派、`src/ui.rs` 的 viewport 追蹤與 help 文字、`src/dialogs.rs` 與 `src/widgets/list.rs` 必要的輔助）、`agent/Dockerfile`（重建驗證）、`config/git-graph/config.toml` 不受影響。
- **相依**：`crossterm::event::KeyCode::PageDown/PageUp`、`ratatui` `Rect::height`、`StatefulList` 既有 `fwd/bwd`。
- **相容性**：純新增按鍵分支，無 API 破壞；`Up/Down/Home/End/B` 等既有快捷鍵行為不變。
- **風險**：若視窗高度追蹤未正確初始化，首輪翻頁可能使用回落值而非精準滿頁，屬可接受的漸進修正。
