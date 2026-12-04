# Design

## Context

目前 `agent/Dockerfile` 為 435 行的多階段建置，包含 `git-builder`、`git-tools-builder`、`herdr-plugins-builder` 與 runtime stage。動機與範圍見 `proposal.md`；行為契約見三個 delta spec。以下是影響實作方式的現況與限制：

- Runtime 使用 `node:26-trixie`（buildpack-deps），base 自帶編譯工具與 `locales-all`。
- npm/pip cache 與多個 installer 產物直接留在 layer，實測 image 約 5.2GB。
- `scripts/coding-agent.zsh` 以 bind mount 提供 host 的 `/var/run/docker.sock`，runtime 不需要 Docker daemon。
- 版本散落在 Dockerfile 與 Makefile；`Makefile` 的 `GO_VERSION=1.26.10` 與 Dockerfile 預設 `1.24.5` 不一致。
- Herdr 在 builder 與 runtime 重複安裝，plugin 也分散在兩個 stage。
- 需要保留的 runtime 功能：Git、Neovim、tmux、zsh、ripgrep、delta、lazygit、glow、bat、fzf、fd、opencode、codex、claude、herdr、codegraph，以及既有 entrypoint 行為。

## Goals / Non-Goals

**Goals:**

- 將 standalone image 降到 3.0 GiB 以內，並讓尺寸成為 CI 可檢查的契約。
- 讓相同版本設定可重現相同 image 內容。
- 讓 builder 與 runtime 的責任邊界清楚，移除重複安裝與重複設定。
- 在預設 build arg 下維持目前所有工具與 entrypoint 行為。

**Non-Goals:**

- 不改變各 agent 的使用方式、CLI 介面或 entrypoint 名稱。
- 不預設啟用 Docker-in-Docker；僅保留 opt-in。
- 不將所有 npm 遞迴相依套件逐一 pin；以 lockfile 或安裝版本為固定單位。
- 不在此變更中重整 Neovim plugin 清單或 Herdr plugin 功能。

## Decisions

### 1. Runtime base 改用 `node:26-trixie-slim`

Runtime 與 builder 都改用 slim base，runtime 明確安裝缺少的套件（`ca-certificates`、`curl`、`wget`、`openssh-client`、`less`、`procps`、`tzdata`、`unzip` 等）。`node:26-trixie-slim` 保留 Node 版本與 Debian codename，變更最小且不需要自建 Node image。

替代方案：改用 `debian:trixie-slim` 加 NodeSource。不採用，因為多一層 Node 安裝步驟與來源信任問題，且目前沒有更換 Node 發行版的需求。

### 2. 以 BuildKit cache mount 處理所有套件管理器

Dockerfile 開頭加 `# syntax=docker/dockerfile:1`，apt、npm、pip、cargo 都使用 `--mount=type=cache`。cache 不進 final image，且重複建置可重用下載。若環境不支援 BuildKit，Makefile 設定 `DOCKER_BUILDKIT=1`；不以「安裝後再 `rm`」作為主要策略，因為那只會多一層 whiteout。

替代方案：在每個 `RUN` 末端清除 cache。保留為 fallback，但 cache mount 對 build 時間與 layer 乾淨度都更好。

### 3. `zsh-in-docker` 使用 `-x` 並固定 script 版本

先由 apt 安裝 `zsh`、`git`、`curl`，再以 `sh zsh-in-docker.sh -x ...` 執行，避免 installer 安裝 `locales-all`。script 先下載再執行，讓下載失敗能中止 build。保留 v1.2.1 並記錄升級方式。

替代方案：自行維護 oh-my-zsh 與 plugin 安裝。不採用，因變更較大且非本次尺寸目標的核心。

### 4. Docker 只安裝 client 元件

預設安裝 `docker-ce-cli`、`docker-buildx-plugin`、`docker-compose-plugin`，移除 `docker-ce` 與 `containerd.io`。新增 `INSTALL_DOCKER_DAEMON=false` build arg；設為 `true` 時才安裝 daemon 與 containerd。這樣保留 DinD 使用者的逃逸口，但預設不付尺寸成本。

### 5. Git 在 builder 編譯、精簡並 strip

`git-builder` 使用 `make -j"$(nproc)"`，加上 `NO_GETTEXT=YesPlease`、`NO_TCLTK=YesPlease`，在 `/git-install` 完成後對 ELF 執行檔 strip，再複製到 runtime。移除 `git-builder` 未使用的 `cargo`。`perl` 預設保留，因為 `git send-email`/`git svn` 仍可能被使用；若確認不需要，再以 `NO_PERL=YesPlease` 與移除 runtime `perl` 作為後續優化。

替代方案：直接使用 Debian 的 `git` 套件。不採用，因為目前需要較新的 Git 行為與既有 alias/feature 相容性。

### 6. Herdr 與 plugin 統一由 builder 產生

在 `herdr-plugins-builder` 安裝 Herdr 本體與全部四個 plugin（含 `herdr-last`、`herdr-pane-id`），strip release binary，prune `.git`、tests、assets 與 cargo 中間產物。Runtime 只 `COPY /usr/local/bin/herdr` 與 `/opt/herdr`，移除 runtime 的下載與 `plugin install`。Registry 與 checkout 路徑在 builder 內驗證存在，缺少時讓 build 失敗。

替代方案：runtime 安裝部分 plugin。不採用，因為會重複下載、增加 layer，且版本可能與 builder 不一致。

### 7. 版本集中在 `docker-bake.hcl`

以 `docker-bake.hcl` 作為唯一版本來源，`Makefile` target 改為呼叫 `docker buildx bake`。Dockerfile 的版本 `ARG` 不提供會造成誤用的預設值；缺少必要 build arg 時以明確檢查 fail-fast。這樣 `make` 與 bake 走同一份版本，直接 `docker build` 也會因缺少 arg 而立即失敗，而不是默默使用舊版。

替代方案：`versions.env` + Makefile 匯出。可行，但只涵蓋 Makefile 入口；bake 能同時服務 Makefile 與 CI，且支援多 target。

### 8. Git 身分移到 entrypoint

移除 `GIT_USER_NAME`/`GIT_USER_EMAIL` build args。`agent/lib/common.sh`（或等價共用檔）提供 `configure_git_identity`，由各 entrypoint 在啟動時依環境變數設定。Dockerfile 只保留與使用者無關的靜態 Git 設定。

替代方案：保留 build args。不採用，因為會寫入 image history，且每次換身分都使 cache 失效。

### 9. Runtime 套件與可選功能

- 移除 `libicu-dev`，只在使用者要求時安裝 runtime ICU。
- 預設移除 `gcc`/`make`，並在 build time 預先安裝常用 treesitter parser；新增 `INSTALL_TREESITTER_TOOLCHAIN=false` opt-in，需要即時編譯時再開。
- 新增 `INSTALL_GO=true`、`INSTALL_PYTHON=false`（維持現狀預設）、`INSTALL_DOCKER_DAEMON=false`。關閉時一併移除對應 binary 與 PATH 設定。
- Agent 安裝集中到單一 builder stage，runtime 只複製安裝樹；`opencode plugin add` 保留 cache mount，避免 498MB layer。

替代方案：一次把所有功能改為預設關閉。不採用，因為會破壞目前使用者的預期；採預設開啟、可明確關閉。

### 10. 建置與 CI 檢查

新增 `scripts/check-image-size.sh`，以 `docker image inspect` 讀取大小並比對 `docker-bake.hcl` 的預算。CI 依序執行 `docker build --check`（或 hadolint）、建置、size check、smoke test。Smoke test 只檢查已啟用工具，避免 optional target 造成誤報。

### 11. `.dockerignore` 採 allowlist

只允許 `agent/`、`config/`、`patch/` 與 Dockerfile 需要的檔案，排除 `.git`、`.codegraph`、cache、IDE 與本機 secrets。這比 denylist 更不容易隨時間漏掉新檔案。

### 12. Entrypoint 共用邏輯

新增 `agent/lib/common.sh`，集中 PATH、Git 身分與共用環境設定；`entrypoint.sh`、`herdr-entrypoint.sh`、`nvim-entrypoint.sh` 只保留各自啟動邏輯。Dockerfile 與 entrypoint 重複的 Git pager/alias 設定只留一處（靜態值留在 image，身分留給 entrypoint）。

## Risks / Trade-offs

- **Slim base 缺少隱含工具** → 以明確 apt 清單補齊，並用 smoke test 驗證每個必要工具。
- **移除 `gcc`/`make` 使 treesitter 無法即時編譯新語言** → 預先安裝常用 parser；提供 `INSTALL_TREESITTER_TOOLCHAIN=true` opt-in，並在 README 說明。
- **移除 Docker daemon 影響 DinD 使用者** → 提供 `INSTALL_DOCKER_DAEMON=true`，README 標示預設僅支援 host socket。
- **Cache mount 需要 BuildKit** → Makefile 設定 `DOCKER_BUILDKIT=1`；文件說明 fallback。
- **Strip 可能破壞少數 binary** → 只 strip ELF，且每个工具在 builder 或 smoke test 執行版本查詢；失敗則排除該檔。
- **`node:26-trixie-slim` 與 upstream installer 相容性** → installer 在 builder 或 runtime 先安裝必要依賴；以 CI 建置驗證。
- **版本集中後直接 `docker build` 需要參數** → 缺少 arg 時 fail-fast，錯誤訊息指向 bake/Makefile；README 更新建置方式。
- **3.0 GiB 預算可能仍需取捨** → P0 完成後立即量測；若仍超標，優先把非核心功能改為預設關閉，並以獨立 change 調整預算，不默默放寬。
- **Pin 版本使安全更新需要手動升級** → 建立定期升級清單與 renovate/dependabot 類流程；digest 更新視為一般變更。
- **npm builder 複製可能破壞 bin symlink 或 postinstall 產物** → 以 `npm pack`/prefix 安裝後完整複製安裝樹，並對每個 CLI 執行版本查詢。
- **Herdr plugin prune 可能移除 runtime 需要的檔案** → 先以 `herdr plugin list` 與實際啟動驗證，再縮減 prune 範圍。

## Migration Plan

1. **P0**：切換 slim base、zsh `-x`、cache mount、Docker CLI-only。每步建置後量測 image size，確認方向。
2. **P1**：移除 `libicu-dev`、Git strip/`NO_GETTEXT`、Herdr builder 整合、`.dockerignore`、pipefail、版本集中、移除身分 build args。
3. **P2**：npm builder、optional targets、資產 prune、entrypoint 共用化。
4. 每個階段都保留可回滾的單一 commit；rollback 以 revert 該階段變更並重建 image 為主。
5. CI 在 P0 後即加入 size budget 與 smoke test，避免後續階段回退。

## Open Questions

- `perl` 與 `git send-email`/`git svn` 是否仍有使用者？若沒有，可在 P2 進一步移除。
- Codex 的 `voice` 資源是否有實際使用？若無，可在 P2 改為 opt-in。
- 3.0 GiB 是否為長期預算，或應在 P0 量測後調整為較嚴格/寬鬆的值？此答案不影響目前 task 拆解。
