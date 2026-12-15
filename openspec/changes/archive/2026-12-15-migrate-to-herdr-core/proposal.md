# Proposal

## Why

Herdr 已演進為 Client/Core 分離的新架構：由無介面的 `herdr-core`（CLI 為 `hc`）在機器端常駐管理長生命週期的 terminal，並支援透過 `--via`（如 `docker exec -i <container> sh -c`）直接承載協定而無須在容器內建置 `sshd`，再由 Herdr App 等 client 端負責視覺化與佈局。本專案目前仍安裝舊版單體 TUI `herdr`、維護 4 個舊版 plugin 並為遠端連線選配 `openssh-server`（`INSTALL_SSHD`），不僅與新版 Herdr App / `hc` 協定不相容，也引入不必要的 SSH daemon 與 plugin 耦合。本次直接全面遷移至 `herdr-core`，移除舊版 `herdr`（不保留向後相容）與容器內 `sshd`，並將實際仍需使用的兩個獨立 TUI 工具（`herdr-file-viewer`、`herdr-openspec`）直接編譯抽出為獨立 binary，可大幅簡化建置、權限管理與連線流程。

## What Changes

- **BREAKING**：完全移除舊版 `herdr`（v0.9.5）且不保留向後相容，改為在 `INSTALL_HERDR=true` 時安裝固定版本與 SHA-256 驗證的 `herdr-core`（`/usr/local/bin/herdr-core` 與 `/usr/local/bin/hc` symlink），不再提供舊版 `herdr` TUI 指令、`/opt/herdr/config.toml`、`herdr` alias、`herdr` zsh completion、`herdr` plugin registry 或舊版 `--workspace` / `HERDR_ENV` 相容層；`INSTALL_HERDR=false` 時不執行任何下載與編譯，亦不於任何映像層殘留產物。
- **BREAKING**：移除 `herdr plugin install` 機制與綁定舊版 `herdr` socket/hook 的兩個 plugin（`herdr-last`、`herdr-pane-id`）；改於 builder stage 直接從固定 commit 編譯 `optioni/herdr-openspec` 與 `smarzban/herdr-file-viewer`，將 stripped binary 抽出安裝至 `/usr/local/bin/herdr-openspec` 與 `/usr/local/bin/herdr-file-viewer`。
- **BREAKING**：移除容器映像檔的 `sshd` / `openssh-server` 與 `INSTALL_SSHD` 建置開關（保留 `openssh-client` 供容器內出站 Git/SSH 使用）；常駐機器模式（`agent/herdr-remote-entrypoint.sh`、`scripts/herdr-machine.sh`）不再啟動 `sshd`、不管理 SSH host keys / `authorized_keys` 與 port 發布，改為常駐 `hc server`，客戶端透過 `hc machine add --via 'docker exec -i ... sh -c'`（跨主機可用 `docker -H ssh://<host> exec -i ... sh -c`）連線。
- 將 `herdr-file-viewer` 設定檔改置於獨立執行預設的 XDG 路徑 `/opt/herdr-file-viewer/config.toml`（搭配既有 `XDG_CONFIG_HOME=/opt`），不需依賴 `HERDR_PLUGIN_CONFIG_DIR`；新增 `config/herdr-core/config.toml` 並複製至 `/opt/herdr-core/config.toml`（設定預設 shell 為 `["/bin/zsh", "-l"]`）。
- **BREAKING**：更新預設互動容器入口（`agent/herdr-entrypoint.sh`、移除舊 `CMD` 與更新 `scripts/coding-agent.zsh`）：預設啟動時背景執行 `hc server start`、前景進入 `zsh -l`（自訂 CMD 直接透傳保留 cwd 與退出碼），並維持 `--init` + daemon 化 `initialize_rtk` 的無 zombie 機制與訊號轉發行為；本機互動容器以獨立 tmpfs 隔離 `herdr-core` state/socket。
- **BREAKING**：遷移常駐機器模式（`agent/herdr-remote-entrypoint.sh`、`scripts/herdr-machine.sh`）：狀態改存於帶機器歸屬標籤的獨立 `${NAME}-core-state` volume（`--fresh` 僅依容器實際掛載與標籤安全移除專屬 state volume，絕不刪除共用 OpenCode/Neovim volumes），以有限逾時優雅停止與健康監控管理 `hc server`，機器就緒探測改用 `hc server status --json`、人讀查詢改用 `hc server status`，並統一 `start` probe、`status`、`shell` 與 `--via` 的 UID/HOME/XDG 環境。
- **BREAKING**：重寫 `scripts/init-workspace.sh` 以適配 `herdr-core`（`hc 0.1.23`）扁平 terminal 模型：改以 `hc run --bg --name ...` 冪等啟動 6 個具名背景 terminals（`opencode`、`codex`、`file-viewer`、`openspec`、`git`、`shell`），於任何變更前執行整組衝突預檢，支援 `--reset` / `--force` / `--on` / `--session` 與完全無副作用的 `--dry-run`。
- 更新 `agent/install_skills.sh`（於 `hc` 可用時原子安裝 `hc --skill` 至 `~/.agents/skills/herdr-core/SKILL.md` 並移除舊版 `~/.agents/skills/herdr`）、`agent/lib/common.sh`（移除舊 `/opt/herdr` 與 `patch_herdr_wrapper`、限定 `/opt/nvim-state` 權限修復不觸及 `herdr-core` 的 `0700` 目錄）、`patch/nvim-clipboard.lua`（改偵測 `HC_TERMINAL_ID`）、`scripts/smoke-test.sh` 與 `README.md`。

## Capabilities

### New Capabilities

- `herdr-core-runtime`: 定義 `herdr-core`（`hc`）核心執行環境、兩個獨立抽出 TUI binary（`herdr-file-viewer`、`herdr-openspec`）及其 XDG 設定、移除映像內 `sshd`、本機互動入口（`hc server` + `zsh`）、常駐機器模式（`herdr-machine.sh` / `herdr-remote-entrypoint.sh` + `hc machine add --via`），以及 `hc --skill` 技能安裝的系統行為契約。

### Modified Capabilities

- `container-image-maintainability`: 更新 builder 與 runtime 責任分離及 runtime 必要工具清單，由舊版 `herdr` + 四個 plugin registry 改為 `herdr-core`（`hc`）+ 兩個獨立抽出的 binary（`herdr-file-viewer`、`herdr-openspec`），並移除 `INSTALL_SSHD`。
- `coding-agent-launcher`: 更新互動容器前景主進程由 `herdr` 改為 `zsh`（搭配背景 `hc server` 與本機 `herdr-core` state tmpfs 隔離），維持無 zombie 回收、參數介面相容與 `tini` 訊號轉發契約。
- `workspace-layout`: 將 `scripts/init-workspace.sh` 由舊版 Herdr TUI 三 tab/split-pane 佈局契約，改寫為 `herdr-core`（`hc`）具名背景 terminals 初始化、整組衝突預檢與冪等管理契約。

## Impact

- **Build & Version Manifest**：`docker-bake.hcl`、`agent/Dockerfile`、`Makefile`、`scripts/smoke-test.sh`（移除 `HERDR_VERSION` / `HERDR_SHA256_*` / `HERDR_LAST_REF` / `HERDR_PANE_ID_REF` / `INSTALL_SSHD`，新增 `HERDR_CORE_VERSION` / `HERDR_CORE_SHA256_LINUX_X86_64` / `HERDR_CORE_SHA256_LINUX_AARCH64`；保留 `INSTALL_HERDR`、`HERDR_OPENSPEC_REF`、`HERDR_FILE_VIEWER_REF`）。
- **Entrypoints & Shared Lib**：`agent/herdr-entrypoint.sh`、`agent/herdr-remote-entrypoint.sh`、`agent/lib/common.sh`、`agent/install_skills.sh`。
- **Host Launchers & Workspace Script**：`scripts/coding-agent.zsh`、`scripts/herdr-machine.sh`、`scripts/init-workspace.sh`。
- **Config & Patches & Docs**：新增 `config/herdr-core/config.toml`，移除 `config/herdr/herdr.toml`，保留並複製 `config/herdr/file-viewer.toml` 至 `/opt/herdr-file-viewer/config.toml`；更新 `patch/nvim-clipboard.lua` 與 `README.md`。
- **相容性**：不保留舊版 `herdr` 向後相容；外部連線端需改用新版 `hc`（`herdr-core`）或 Herdr App 透過 `hc machine add --via` 連線，不再需要於容器暴露 SSH port。
