# container-image-size Specification

## Purpose

定義 coding agent container image 的尺寸上限與 layer 衛生規則，確保最終 image 只包含執行期真正需要的內容，且尺寸衰退會在 CI 被偵測。

## Requirements

### Requirement: Image 尺寸預算

專案 SHALL 在版本控制的設定中定義 standalone image 的最大尺寸預算為 3.0 GiB（amd64，未壓縮），且建置流程 MUST 在超過預算時失敗。

#### Scenario: CI 阻擋尺寸超標

- **WHEN** CI 建置 standalone image
- **THEN** CI SHALL 量測最終 image 大小
- **AND** 若超過 3.0 GiB，建置 SHALL 失敗並顯示目前大小

#### Scenario: 預算文件存在

- **WHEN** 維護者查看版本控制設定
- **THEN** SHALL 能找到唯一的 image 尺寸預算定義
- **AND** 該定義 SHALL 與 CI 使用值一致

### Requirement: Runtime base 為最小化映像

Runtime stage SHALL 使用 slim 的 Node.js base image，且 MUST NOT 繼承 `locales-all` 或通用編譯工具鏈。

#### Scenario: 不含 locales-all

- **WHEN** 檢查建置完成的 image
- **THEN** `locales-all` 套件 SHALL 不存在
- **AND** 系統 locale SHALL 仍能提供 UTF-8 行為

#### Scenario: 必要工具明確宣告

- **WHEN** 從 slim base 建置 runtime
- **THEN** Dockerfile SHALL 明確列出所有 runtime 需要的系統套件
- **AND** 建置 SHALL NOT 依賴 full base image 隱含提供的工具

### Requirement: 套件管理器 cache 不進入 image

最終 image SHALL NOT 包含 npm、pip、cargo 或 apt 的套件 cache，以及安裝過程產生的暫存檔。

#### Scenario: npm cache 不存在

- **WHEN** 檢查最終 image 的檔案系統
- **THEN** `/root/.npm` SHALL 不存在或為空
- **AND** 安裝 npm 套件的 RUN 指令 SHALL 在同一層清除 cache 或使用 cache mount

#### Scenario: pip 與 cargo cache 不存在

- **WHEN** 檢查最終 image 的檔案系統
- **THEN** `/root/.cache/pip` SHALL 不存在或為空
- **AND** cargo registry 與 build 中間產物 SHALL NOT 出現在 runtime stage

### Requirement: Docker 僅提供 client 功能

Runtime image SHALL 只包含 Docker CLI、buildx 與 compose plugin，且 MUST NOT 包含 Docker daemon 或 containerd，除非使用者以明確的 build arg 啟用。

#### Scenario: 預設使用 host socket

- **WHEN** 未啟用 Docker daemon build arg 建置 image
- **THEN** `dockerd` 與 `containerd` SHALL 不存在
- **AND** `docker`、`docker buildx`、`docker compose` SHALL 能對掛載的 host socket 執行

#### Scenario: 明確啟用 daemon

- **WHEN** 使用者以 opt-in build arg 要求 Docker daemon
- **THEN** 建置 SHALL 安裝 daemon 與 containerd
- **AND** 預設建置行為 SHALL 維持不含 daemon

### Requirement: 執行檔精簡

複製到 runtime 的 ELF 執行檔 SHALL 移除 debug symbols，除非移除後會破壞執行。

#### Scenario: Git 已 strip

- **WHEN** 檢查 runtime 的 `git` 執行檔
- **THEN** 該檔 SHALL NOT 包含 debug symbols
- **AND** `git --version` SHALL 成功執行

#### Scenario: 其他工具已 strip

- **WHEN** 檢查從 builder 複製的 Rust 或 Go 執行檔
- **THEN** 可 strip 的檔案 SHALL 已移除 debug symbols
- **AND** 該工具的基本版本查詢指令 SHALL 成功執行

### Requirement: 非必要資產不進 runtime

Runtime image SHALL NOT 包含 clone 來源的 `.git`、測試、文件、範例資產或未使用的 agent 資源。

#### Scenario: 無 clone metadata

- **WHEN** 掃描 runtime 檔案系統
- **THEN** 由 clone 而來的 `.git` 目錄 SHALL 不存在
- **AND** plugin checkout 的測試與範例資產 SHALL 已移除

#### Scenario: 未使用資源已移除

- **WHEN** 建置預設 image
- **THEN** 未啟用的語音、範例或文件資源 SHALL NOT 被複製到 runtime
- **AND** 對應功能仍可透過明確 opt-in 取得
