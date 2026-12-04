# Proposal

## Why

目前 `agent/Dockerfile` 建出的 image 約 5.2GB，主要來自非 slim 的 base image、未清理的 npm/pip cache、`zsh-in-docker` 安裝的 `locales-all`、runtime 不需要的 Docker daemon/containerd，以及未 strip 的 Git binary。同時版本散落在 Dockerfile 與 Makefile、多處使用 `@latest`/`main`、build-time 注入 Git 身分，使建置結果難以重現與維護。此變更將先前分析的三個階段（P0/P1/P2）整理成可驗收的 spec，讓後續實作有明確界線與優先順序。

## What Changes

### Phase P0 — 立即尺寸優化（最高 ROI）

- 將 runtime base 從 `node:26-trixie` 改為 `node:26-trixie-slim`，並在 Dockerfile 中明確補回 runtime 真正需要的套件。
- `zsh-in-docker` 改用 `-x` 跳過依賴安裝，避免 `locales-all`（約 236MB）；下載與執行改為可失敗的明確步驟。
- npm / pip / cargo / apt 改用 BuildKit cache mount，或在同一個 `RUN` 內清除，確保 cache 不進入 final image layer。
- Docker 只安裝 `docker-ce-cli`、`docker-buildx-plugin`、`docker-compose-plugin`，移除 `docker-ce` 與 `containerd.io`，因為 runtime 是掛載 host 的 `/var/run/docker.sock`。

### Phase P1 — 可維護性與建置穩定性

- 移除 runtime 不必要的 `libicu-dev`；重新評估 `gcc`/`make`（treesitter 即時編譯）與 `perl`（git send-email/svn）是否為必要功能。
- Git 在 `git-builder` 內 strip，並使用 `NO_GETTEXT`/`NO_TCLTK` 減少翻譯檔與 GUI 工具；移除 `git-builder` 未使用的 `cargo`。
- 將 herdr 本體與所有 plugin 統一在 builder 安裝，runtime 只 `COPY` 結果，移除重複下載與重複 plugin 安裝 layer。
- 新增 `.dockerignore`、`# syntax=docker/dockerfile:1`、`SHELL ["/bin/bash", "-euo", "pipefail", "-c"]`，並以 `COPY --chmod` 取代最後的 `chmod` layer。
- 集中版本來源（例如 `versions.env` 或 `docker-bake.hcl`），修正 `Makefile` 與 Dockerfile 的 `GO_VERSION` 不一致；pin 住 base image digest、`@latest`、`main` 與 installer 版本。
- 移除 build-time `GIT_USER_NAME`/`GIT_USER_EMAIL`，改由 entrypoint 從 runtime 環境變數設定，避免身分寫入 image history 與造成 cache invalidation。

### Phase P2 — 重構與可選功能

- 將 npm 全域套件安裝拆到獨立 builder stage，只把必要產物複製到 runtime。
- 將 Python、Go、Docker daemon、各 agent 改為 optional build target 或 build arg，預設維持目前功能但可裁剪。
- prune herdr/codex/nvim/plugin checkout 的 `.git`、tests、assets、voice 等非必要檔案（在產生它們的同一 stage 內完成）。
- 合併 `entrypoint.sh`、`herdr-entrypoint.sh`、`nvim-entrypoint.sh` 的共用邏輯，移除 Dockerfile 與 entrypoint 重複的 Git 設定。

## Capabilities

### New Capabilities

- `container-image-size`: 定義最終 image 的尺寸預算、layer 衛生（cache 與 build artifact 不得殘留）、base image 選擇與 binary 精簡規則。
- `container-build-reproducibility`: 定義版本 pin、集中版本來源、installer 可驗證性，以及 build 失敗必須被正確回報。
- `container-image-maintainability`: 定義 runtime 套件最小化、builder/runtime 責任分離、設定單一來源與 entrypoint 整合。

### Modified Capabilities

- 無。專案目前沒有任何既有 spec，三個 capability 皆為新增。

## Impact

- `agent/Dockerfile`: 主要變更檔案。
- `Makefile`: 版本傳遞與 `GO_VERSION` 預設值需與 Dockerfile 對齊。
- `agent/entrypoint.sh`、`agent/herdr-entrypoint.sh`、`agent/nvim-entrypoint.sh`: Git 身分設定與共用邏輯調整。
- 新增 `.dockerignore` 與版本集中檔（`versions.env` 或 `docker-bake.hcl`）。
- 建置流程與 CI: 新增 image size 預算、smoke test、`docker build --check` 或 hadolint 檢查。
- Runtime 行為: 若移除 `gcc`/`make` 或將 Python/Go 改為可選，需確認對應使用情境仍被涵蓋；Docker daemon 移除後僅支援 host socket 模式。
