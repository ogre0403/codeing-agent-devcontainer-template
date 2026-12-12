# Spec Delta

## ADDED Requirements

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
