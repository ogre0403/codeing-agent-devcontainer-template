# Spec Delta

## MODIFIED Requirements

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
