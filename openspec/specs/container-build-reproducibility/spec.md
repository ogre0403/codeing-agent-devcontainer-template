# container-build-reproducibility Specification

## Purpose

定義 container image 建置的可重現性契約，確保相同版本設定能產生相同內容，並讓外部下載、版本來源與建置失敗都能被追蹤與驗證。

## Requirements

### Requirement: 外部輸入固定版本

所有 base image、installer、Git ref 與套件版本 SHALL 固定到不可變的版本、digest 或 commit；建置 MUST NOT 使用 `@latest` 或浮動分支。

#### Scenario: 沒有浮動 tag

- **WHEN** 掃描 Dockerfile 與相關建置設定
- **THEN** 不存在 `@latest`
- **AND** Git ref SHALL 為 tag 或 commit，而非 `main`/`master`

#### Scenario: Base image 可驗證

- **WHEN** 建置 image
- **THEN** 每個 base image SHALL 使用版本 tag 或 digest
- **AND** 相同設定重複建置 SHALL 取得相同 base 內容

### Requirement: 版本單一來源

所有工具鏈與套件版本 SHALL 定義在單一版本控制來源，並由 Dockerfile 與 Makefile/build target 共同讀取。

#### Scenario: Go 版本一致

- **WHEN** 使用 Makefile 或直接使用 Docker build 建置
- **THEN** Go 版本 SHALL 與版本來源宣告一致
- **AND** 不存在 Dockerfile 與 Makefile 各有一套預設值的情況

#### Scenario: 版本更新只改一處

- **WHEN** 維護者升級任一工具版本
- **THEN** 只需修改版本來源
- **AND** 所有建置入口 SHALL 自動套用新版本

### Requirement: 建置失敗必須可見

建置 SHALL 使用嚴格的 shell 設定，讓下載、PATCH 或管線錯誤使 build 失敗，而不是被後續指令掩蓋。

#### Scenario: Installer 下載失敗

- **WHEN** installer 或 tarball 下載失敗
- **THEN** 建置 SHALL 以非零狀態失敗
- **AND** 錯誤訊息 SHALL 指出失敗的步驟

#### Scenario: PATCH 套用失敗

- **WHEN** patch 無法套用到預期來源
- **THEN** 建置 SHALL 失敗
- **AND** SHALL NOT 以未修改的來源繼續建置

### Requirement: Build context 受控

Docker build context SHALL 只包含 Dockerfile 需要的檔案，排除版本控制、索引、cache 與 secrets。

#### Scenario: 排除非必要檔案

- **WHEN** 送出 build context
- **THEN** `.git`、`.codegraph`、cache 目錄與本機 secrets SHALL 被排除
- **AND** Dockerfile 需要的 `agent/`、`config/`、`patch/` SHALL 仍可取得

#### Scenario: Context 內容可預期

- **WHEN** 在不同開發者機器建置
- **THEN** build context 的檔案集合 SHALL 只由 `.dockerignore` 規則決定
- **AND** SHALL NOT 因本機暫存檔而改變

### Requirement: 不將個人身分寫入 image

建置 MUST NOT 將 Git 使用者名稱或 email 寫入 image layer 或 history；身分 SHALL 在 runtime 由環境變數設定。

#### Scenario: Image history 不含身分

- **WHEN** 檢查 image history 或 layer metadata
- **THEN** SHALL NOT 出現 Git 使用者名稱或 email
- **AND** 更換身分 SHALL NOT 使建置 cache 失效

#### Scenario: Runtime 設定身分

- **WHEN** container 以 `GIT_USER_NAME` 與 `GIT_USER_EMAIL` 啟動
- **THEN** entrypoint SHALL 設定對應的 Git 全域身分
- **AND** 未提供變數時 SHALL 保持未設定

### Requirement: 建置設定可檢查

專案 SHALL 提供自動檢查，驗證 Dockerfile 結構、版本固定與 image 尺寸預算。

#### Scenario: 靜態檢查

- **WHEN** CI 執行建置前檢查
- **THEN** SHALL 執行 Dockerfile lint 或 `docker build --check`
- **AND** 發現未固定版本或語法問題時 SHALL 失敗

#### Scenario: Smoke test

- **WHEN** image 建置完成
- **THEN** CI SHALL 執行已啟用工具的基本版本查詢
- **AND** 任一必要工具失敗時 SHALL 使建置失敗
