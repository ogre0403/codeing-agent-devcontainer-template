# Design

## Context

- 現況：`agent/Dockerfile` 含 `git-builder`（編譯 Git）與 `git-tools-builder`（`FROM rust:…` 編譯 `git-graph` + `git-igitt` + `cargo update -p libgit2-sys` + `patch patch/git-igitt-delta.patch`）兩個前期 stage；`docker-bake.hcl` 定義 `GIT_IGITT_VERSION=0.2.1`、`GIT_GRAPH_VERSION=0.9.1`、`LIBGIT2_SYS_VERSION`、`RUST_GIT_TOOLS_BASE`；runtime 透過 `COPY --from=git-tools-builder` 引入二進位，並在 `/opt/git-graph/config.toml` 掛載設定。
- `scripts/init-workspace.sh` 將 `git` role 定義為 `tools: ["git-igitt", "git-igtii", "git-graph"]`，probe 與 dry-run 均列舉三者；`agent/lib/common.sh` 對 `/opt/git-graph` 做權限修復與 `chmod 0777`。
- 需求：完全移除 `git-igitt` / `git-graph`（含自行編譯邏輯、版本變數、patch 與設定），改為 `apt` 安裝 `tig`。

## Goals / Non-Goals

**Goals:**
- 零殘留移除所有 `git-igitt`/`git-graph` 相關 build inputs、stage、檔案與設定
- `tig` 以系統套件可靠安裝，smoke test 通過
- `init-workspace.sh` 的 `git` pane 僅依賴 `tig`，probe/dry-run/建立邏輯一致
- 建置時間預期減少（移除 Rust 編譯 stage）；image size 預期減少（以 `scripts/check-image-size.sh` 與 `docker images` 實測驗證，非僅宣稱，見 tasks 5.2）

**Non-Goals:**
- 不為 `tig` 增加客製化 patch 或主題（沿用 Debian 預設）
- 不引入新的 spec capability（僅修改既有兩個）
- 不改變 `git` 以外的 5 個 role（`opencode/codex/file-viewer/openspec/shell`）
- 不處理 `tig` 與 `delta` pager 的深度整合（沿用既有 `delta` 全域 Git pager 設定）

## Decisions

### Decision 1: 完全刪除 `git-tools-builder` stage
- **選擇**：刪除 `FROM ${RUST_GIT_TOOLS_BASE} AS git-tools-builder` 整段，包含其 `ARG`、`apt-get build-essential`、`cargo build git-graph / git-igitt`、`COPY patch/git-igitt-delta.patch`。
- ** rationale**：該 stage 僅服務 `git-igitt`/`git-graph`，無其他消費者；移除後可省去 `rust` base pull 與編譯 cache。
- **替代方案**：保留空 stage 供未來工具 — 拒絕，空 stage 增加維護負擔且 `docker buildx bake` 仍需解析無用 `RUST_GIT_TOOLS_BASE` arg。

### Decision 2: 移除 `RUST_GIT_TOOLS_BASE` 與三個版本變數
- **選擇**：自 `agent/Dockerfile` 頂層 `ARG`、兩處 `ARG` 驗證區塊（含 `git-builder` stage 與 `git-tools-builder` stage 各自的 stage-local `ARG GIT_IGITT_VERSION / GIT_GRAPH_VERSION / LIBGIT2_SYS_VERSION` 宣告與對應 `${...:? ... is required}` 驗證行）、`docker-bake.hcl` 的 `variable` 與 `target.args` 中移除 `GIT_IGITT_VERSION`、`GIT_GRAPH_VERSION`、`LIBGIT2_SYS_VERSION`；`RUST_GIT_TOOLS_BASE` 若 `grep -R RUST_GIT_TOOLS_BASE --include=Dockerfile --include=*.hcl` 確認無其他引用則一併移除（移除其頂層 `ARG` 與 `FROM ${RUST_GIT_TOOLS_BASE} AS git-tools-builder`）。
- **替代方案**：保留變數但設空值 — 拒絕，會讓 `:` 驗證失效且誤導「可選」。

### Decision 3: 透過 `apt-get install tig` 安裝
- **選擇**：在 runtime stage 現有 `apt-get install` 區塊（已含 `bash/bubblewrap/.../tmux/zsh` 與鏡像 `sed`）中新增 `tig`，並在後續驗證層 `RUN tig --version && tig --help >/dev/null`。
- ** rationale**：`tig` 在 Debian trixie 官方庫已提供（`apt-cache policy tig` 實測 `2.5.8-1+b1`，來源 `debian.cs.nycu.edu.tw/debian trixie/main`），無需編譯；與系統套件 `tmux`/`zsh`/`tzdata`/`ripgrep` 一致透過 `apt` 管理（注意：`delta`/`lazygit`/`bat`/`fzf`/`fd` 等為 GitHub release 二進位下載，非系統套件，本次不與之類比）。
- **替代方案**：從原始碼編譯 `tig` — 拒絕，增加 `libncurses` 編譯依賴且無版本優勢。
- **固定性**：`tig` 使用 Debian trixie 倉庫浮動版本，非 digest pin；即使基礎映像 `node@sha256:...` 相同，`apt update` 仍可能取得倉庫內修補版差異。如需嚴格可重現可在 `apt-get install tig=2.5.8-1+b1` 指定版號，但本次沿用浮動版以減少維護，並於 proposal 明確為「使用 trixie 倉庫浮動版本」而非「固定於倉庫版本」。

### Decision 4: 刪除關聯檔案與 runtime 設定
- **選擇**：刪除 `patch/git-igitt-delta.patch`、`config/git-graph/config.toml`（若為空目錄則 `rmdir config/git-graph`），移除 `Dockerfile` 中 `COPY patch/git-igitt-delta.patch`、`COPY config/git-graph/config.toml /opt/git-graph/config.toml`、`mkdir -p .../opt/git-graph` 與 `chmod 0777 /opt/git-graph`、`/opt` 本身需 0777 的 `git-graph` 註解、`COPY --from=git-tools-builder`、`RUN git-graph --help >/dev/null && git-igitt --help >/dev/null` 段落；清理 `agent/lib/common.sh` 中所有 `/opt/git-graph` 邏輯（`mkdir -p` 清單含 `/opt/git-graph`、`chmod 0777` 清單含 `/opt/git-graph`、`chmod 0777 /opt` 的 `git-graph` 註解、`prepare_host_user` / `common_init` 中對 `/opt/git-graph` 的 `if [ -d /opt/git-graph ]` 權限修復與註解），`tig` 無需 `/opt/git-graph` 目錄故直接移除，不新增替代註解。
- ** rationale**：避免殘留空目錄與 dead config 造成混淆；`tig` 不依賴 `/opt/git-graph`。

### Decision 5: `init-workspace.sh` 單一工具替換
- **選擇**：`MANAGED_SPECS[5]` `tools` 由 `["git-igitt","git-igtii","git-graph"]` 改為 `["tig"]`，`PROBE_CANDIDATES` 同步精簡；註解 `# git — 依序嘗試 ...` 改為 `# git — tig`；`--dry-run` 預覽中 `<resolved-git-igitt|...>` 改為 `<resolved-tig>`。
- **替代方案**：保留 fallback 列表 `["tig","git-igitt"]` — 拒絕，已要求完全移除，fallback 會讓驗證無法捕捉殘留二進位。

## Risks / Trade-offs

- **[Risk] `tig` 鍵位與 `git-igitt` 差異導致使用者不適應** → Mitigation：於 `README` / `config/instructions` 更新 `git` pane 說明；`tig` 與 `git-igitt` 鍵位不同但為業界標準，具體鍵位以 `tig --help` 與目標映像內 `man tig`（或 `tig` 官方文件）為準，接受短期學習成本。
- **[Risk] Debian trixie 的 `tig` 版本過舊缺功能** → Mitigation：以目標映像實測 `tig --help`（`2.5.8` 支援 `log/show/reflog/blame/grep/refs/stash/status` 與 `+<number>/-C <path>/-v/-h`，見 `apt-cache policy tig`）驗證基本瀏覽可用；如需新功能可在未來切至 backports。
- **[Risk] 殘留引用未清（`common.sh` / 文件）導致 `grep git-igitt` 仍命中** → Mitigation：於 `tasks.md` 明確列出 `grep -r` 驗收步驟；CI 可加入 `grep -r git-igitt` 零命中檢查。
- **[Risk] 移除 `RUST_GIT_TOOLS_BASE` 影響未來 Rust 工具** → Mitigation：若未來需 Rust 工具可重加 `RUST_HERDR_BASE` 已存在；`RUST_GIT_TOOLS_BASE` 專用於 git tools，移除不影響 `herdr-builder`。
- **[Risk] Image smoke test 失效（原 `git-igitt --help` 檢查）** → Mitigation：替換為 `tig --help` / `tig --version`；`docker build --check` 仍通過。

## Migration Plan

1. 合併本 change 後，執行 `make build-coding-agent` 驗證無 `GIT_IGITT_VERSION is required` 未定義錯誤（先驗證 bake 設定，再完整建置）
2. 執行 `docker run --rm < image> tig --version` 與 `scripts/init-workspace.sh --dry-run` 確認預覽顯示 `tig` 且不含 `git-igitt`
3. 以新映像重建容器（`coding-agent` 新容器或 `docker build` 後 `docker run`），確認目標 Core 的 `PATH` 可解析 `tig`（`hc exec --cwd <ws> -- tig --version` 成功），再對目標 `--cwd` 執行 `scripts/init-workspace.sh --cwd <ws> --reset` 重建 `git` pane 為 `tig`；注意既有容器未重建映像前 `tig` 不存在，`--reset` 會因工具缺失保留舊 live terminal 而非自動替換
4. Rollback：若 `tig` 不符需求，revert 本 change 即可恢復 `git-tools-builder` 與版本變數（patch 檔案需自 git 歷史取回），並需重新 `make build-coding-agent` 重建映像與容器

## Open Questions

- 是否需為 `tig` 提供預設 `~/.tigrc`（例如 `view-log display = author:yes`）？目前決議：不預設，待使用者回饋再議。
- `tig` 版本是否需在 `docker-bake.hcl` 新增 `TIG_VERSION` 並改為 `apt-get install tig=${TIG_VERSION}` 釘選？目前決議：沿用 Debian 庫浮動版，減少維護；若 CI 需可重現再補釘。

