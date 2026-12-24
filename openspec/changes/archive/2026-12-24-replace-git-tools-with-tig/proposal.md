# Proposal

## Why

`git-igitt` 與 `git-graph` 為專案自行編譯的 Rust TUI 工具（依賴 `libgit2-sys` 與 patch `git-igitt-delta.patch`），建置成本高、維護負擔重，且功能與社群成熟的 `tig` 高度重疊。改為安裝 `tig`（Debian 官方套件）可簡化 `agent/Dockerfile` 與 `docker-bake.hcl`、縮短建置時間並降低 cache 失效風險，同時保留 `init-workspace.sh` git pane 的核心瀏覽價值。

## What Changes

- **移除編譯與版本宣告**：自 `agent/Dockerfile` 完全移除 `git-igitt` / `git-graph` 相關邏輯，包含：頂層 `ARG GIT_IGITT_VERSION / GIT_GRAPH_VERSION / LIBGIT2_SYS_VERSION`、頂層 `ARG RUST_GIT_TOOLS_BASE`（經 `grep` 確認無其他引用後移除）、`git-builder` stage 內的 stage-local `ARG GIT_IGITT_VERSION / GIT_GRAPH_VERSION / LIBGIT2_SYS_VERSION` 三行宣告及其 `:` 驗證塊中對應 `${...:? ... is required}` 行、`git-tools-builder` stage 內的 stage-local `ARG` 三行宣告與驗證、整個 `git-graph` 與 `git-igitt` 的 `cargo build` 區塊（含 `COPY patch/git-igitt-delta.patch`、`patch -p1`、`cargo update -p libgit2-sys`、`cargo build --features git2/vendored-libgit2`、`install` / `strip`）、`COPY --from=git-tools-builder /git-tools-install/...` 與 `RUN git-graph --help && git-igitt --help` 驗證；移除 `FROM ${RUST_GIT_TOOLS_BASE} AS git-tools-builder` 整個 stage。
- **移除版本來源與安裝參數**：自 `docker-bake.hcl` 移除 `variable "GIT_IGITT_VERSION"` / `variable "GIT_GRAPH_VERSION"` / `variable "LIBGIT2_SYS_VERSION"` / `variable "RUST_GIT_TOOLS_BASE"` 及其在 `target "coding-agent" args` 中的傳遞；若 `RUST_GIT_TOOLS_BASE` 無其他用途則一併移除。
- **移除關聯檔案與設定**：刪除 `patch/git-igitt-delta.patch` 與 `config/git-graph/config.toml`（含 `COPY config/git-graph/config.toml /opt/git-graph/config.toml` 與 `mkdir -p /opt/git-graph` / `chmod 0777 /opt/git-graph` 相關行），並清理 `agent/lib/common.sh` 中關於 `/opt/git-graph` 的目錄建立與權限修復邏輯。
- **安裝 `tig`**：在 `agent/Dockerfile` runtime stage 透過 `apt-get install -y tig` 安裝 `tig`（利用現有 `sed` 鏡像與 `apt-get` 層，使用 Debian trixie 倉庫的浮動版本 `2.5.x`；`apt update` 後可能取得同倉庫內修補版差異，非由基礎映像 digest 間接固定；不引入額外編譯依賴），並以 `tig --help` / `tig --version` 作為 smoke 驗證。
- **更新 workspace 佈局腳本**：`scripts/init-workspace.sh` 中 `git` role 的 `MANAGED_SPECS` 與 `PROBE_CANDIDATES` 由 `["git-igitt", "git-igtii", "git-graph"]` 改為 `["tig"]`，註解與 `--dry-run` 預覽文字同步更新；`common.sh` / 文件中提及 `git-igitt` / `git-graph` 的歷史說明一併清理。
- **BREAKING**：容器內不再提供 `git-igitt` / `git-graph` 二進位與其客製 patch 行為（綠底白字選取、預設顯示 branch list、`PageUp`/`PageDown` 分頁、delta 整合等）；`git` pane 改為 `tig` 互動。

## Capabilities

### New Capabilities

- 無（本 change 為替換既有工具，未引入全新能力邊界）

### Modified Capabilities

- `git-igitt-integration`: 移除既有 5 項 Requirement 對 `git-igitt` 的客製化（綠底白字選取、預設 branch list、持久化設定、delta 整合、PageUp/PageDown 翻頁）—— 該能力隨工具移除而退役，本 change 的 delta spec 以 `REMOVED` 標記全量需求。
- `workspace-layout`: 調整 `scripts/init-workspace.sh` 對 `git` role 的工具解析與 probe 邏輯，由依序嘗試 `git-igitt / git-igtii / git-graph` 改為單一 `tig`；相關 Scenario 的工具名稱與 dry-run 預覽期望需更新。

## Impact

- **影響檔案**：`agent/Dockerfile`、`docker-bake.hcl`、`scripts/init-workspace.sh`、`agent/lib/common.sh`、`patch/git-igitt-delta.patch`（刪除）、`config/git-graph/config.toml`（刪除）、`.dockerignore` / `Makefile` 若有間接引用。
- **建置**：移除 Rust 編譯 stage，縮短 `docker buildx bake` 時間與 cache 體積；不再需要 `RUST_GIT_TOOLS_BASE` 基礎映像與 `libgit2-sys` 版本釘選。
- **執行期**：`git` pane 啟動指令由 `git-igitt` 改為 `tig`；XDG 路徑 `/opt/git-graph` 不再需要，改為 `tig` 預設讀取 `~/.tigrc` / `/etc/tigrc`（無客製設定）。
- **相容性**：依賴 `git-igitt` 客製鍵位（`B` 切換 branch、`PageUp`/`PageDown`）的自動化或文件需更新；無 API 層級 breaking，僅 TUI 互動行為變更。
