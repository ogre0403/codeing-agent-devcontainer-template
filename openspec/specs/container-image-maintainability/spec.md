# container-image-maintainability Specification

## Purpose

定義 container image 的維護性契約，確保 builder 與 runtime 責任清楚、runtime 功能仍完整、設定只有單一來源，且可選功能能以明確開關裁剪。

## Requirements

### Requirement: Builder 與 runtime 責任分離

編譯工具鏈、原始碼與套件下載 SHALL 留在 builder stage；runtime stage MUST 只接收執行期需要的產物。

#### Scenario: Herdr 在 builder 完成

- **WHEN** 建置 runtime image（`INSTALL_HERDR=true`）
- **THEN** runtime SHALL NOT 下載或編譯 `herdr-core`、`herdr-file-viewer` 或 `herdr-openspec`
- **AND** `herdr-core`（含 `hc` symlink）與兩個獨立抽出的 TUI binary（`herdr-file-viewer`、`herdr-openspec`）SHALL 由 builder 完成校驗與編譯後，僅複製執行檔與設定檔至 runtime

#### Scenario: Runtime 不含編譯器

- **WHEN** 檢查預設 runtime image
- **THEN** 未啟用即時編譯功能時 SHALL NOT 包含 `gcc` 或 `make`
- **AND** 已預先編譯的語言 parser SHALL 仍可使用

### Requirement: Runtime 功能維持完整

精簡後的 image SHALL 仍提供文件記載的開發工具與 agent，且預設建置的行為 MUST 與目前功能集一致（其中舊版 `herdr` TUI 與其 shell alias 由 `herdr-core` (`hc`) 及獨立抽出的 `herdr-file-viewer`、`herdr-openspec` 取代）。

#### Scenario: 必要工具可用

- **WHEN** 對預設 image 執行 smoke test
- **THEN** `git`、`nvim`、`tmux`、`zsh`、`rg`、`delta`、`lazygit`、`glow`、`bat`、`fzf`、`fd` SHALL 可執行
- **AND** `opencode`、`codex`、`claude`、`herdr-core`（`hc`）、`herdr-file-viewer`、`herdr-openspec`、`codegraph` SHALL 可執行

#### Scenario: Shell 設定仍生效

- **WHEN** 啟動 container 並開啟 zsh 或 tmux
- **THEN** PATH、alias（除已移除之舊版 `herdr` alias 外）、pager 與 Git 設定 SHALL 與目前行為一致
- **AND** 既有 entrypoint 入口 SHALL 仍可啟動

### Requirement: 設定只有單一擁有者

靜態預設設定 SHALL 只在 image build 或單一設定檔定義；使用者與環境相關設定 SHALL 在 runtime entrypoint 定義，且同一設定 MUST NOT 在多處重複。

#### Scenario: Git 設定不重複

- **WHEN** 檢查 Dockerfile 與 entrypoint
- **THEN** Git pager、alias 等靜態設定 SHALL 只有一個定義位置
- **AND** 身分、路徑等環境相關設定 SHALL 由 entrypoint 處理

#### Scenario: 共用初始化邏輯

- **WHEN** 任一 entrypoint 啟動
- **THEN** 共用初始化 SHALL 由單一共用實作提供
- **AND** 各 entrypoint SHALL 只保留自身專屬邏輯

### Requirement: 可選功能以明確開關控制

Python、Go、Docker daemon 與各 agent 的安裝 SHALL 由文件記載的 build arg 或 target 控制，且預設值 MUST 維持目前功能。

#### Scenario: 預設建置維持功能

- **WHEN** 使用預設 build arg 建置
- **THEN** 目前所有 agent 與工具 SHALL 仍被安裝
- **AND** 使用者 SHALL 不需要新增參數即可得到既有功能

#### Scenario: 裁剪未使用功能

- **WHEN** 使用者關閉 Python、Go 或 Docker daemon
- **THEN** 對應套件與 binary SHALL NOT 出現在 image
- **AND** 其餘功能 SHALL 不受影響

### Requirement: 重複工作消除

建置流程 SHALL NOT 重複安裝、下載或編譯同一個工具；相同產物 MUST 只產生一次並被重複使用。

#### Scenario: Plugin 只安裝一次

- **WHEN** 建置啟用 `INSTALL_HERDR=true` 的 image
- **THEN** 原 plugin 工具（`herdr-file-viewer` 與 `herdr-openspec`）與 `herdr-core` SHALL 只在 builder stage 編譯或下載一次並抽出 binary
- **AND** runtime stage SHALL NOT 執行任何 plugin install 或重新編譯動作

#### Scenario: 架構映射集中

- **WHEN** 新增或修改支援的目標架構
- **THEN** 架構到 artifact 名稱的映射 SHALL 集中管理
- **AND** SHALL NOT 需要在多個 RUN 區塊重複修改

### Requirement: 變更可被審查

Dockerfile 相關變更 SHALL 能透過版本控制與 CI 審查，包含尺寸變化、工具版本與功能清單。

#### Scenario: 尺寸變化可見

- **WHEN** 送出變更 Dockerfile 的 pull request
- **THEN** CI SHALL 回報 image 尺寸變化
- **AND** 超過預算時 SHALL 阻擋合併

#### Scenario: 工具清單可追蹤

- **WHEN** 維護者查看版本來源
- **THEN** SHALL 能辨識所有安裝的工具與版本
- **AND** 新增工具時 SHALL 有明確的宣告位置
