# Design

## Context

本專案以 `docker-bake.hcl` 作為唯一版本來源，透過多階段 `agent/Dockerfile` 建置獨立 coding-agent 映像檔，並搭配四個 entrypoint（`agent/entrypoint.sh`、`agent/herdr-entrypoint.sh`、`agent/herdr-remote-entrypoint.sh`、`agent/nvim-entrypoint.sh`）與宿主端腳本（`scripts/coding-agent.zsh`、`scripts/herdr-machine.sh`、`scripts/init-workspace.sh`）支援本機互動與常駐機器模式。動機與變更範圍見 `proposal.md`，外部行為契約見各 capability delta spec。本次全面移除舊版 `herdr`（不保留向後相容）與映像內 `sshd`。

影響設計的既有約束與上游特性（已對照本機 `hc 0.1.23` 實測與 `hc schema`）：
- `herdr-core`（`hc` `0.1.23`）為無介面 terminal runtime，官方於 `https://releases.herdr.dev/core/<version>/herdr-core-linux-<arch>.tar.gz` 發布靜態 Linux binary（支援 `x86_64` 與 `aarch64`），無 TUI、無 plugin 系統、無 `completion` 子命令。
- `hc 0.1.23` 的 CLI 語法特性：
  - 本機 session 透過 `HC_SESSION` 環境變數選擇（無頂層 `--session` 旗標）；遠端 session 於 `hc machine add --session` 設定。
  - `hc ls --all --json` 不支援 `--on`，而是回傳精簡摘要 JSON：`{"hidden_finished": ..., "terminals": [...], "machines": [...]}`（無遠端機器時省略 `machines` 鍵；未命名 terminal 省略 `name` 鍵；各摘要項不含 `labels`，完整 `labels` 與必含 `name` 鍵由 `hc get <address> --json` 回傳）；本機 terminal 的 `address` 無 `/`（如 `t7`），遠端機器 terminal 的 `address` 為 `<machine>/<id>`（如 `box/t7`）；已加入機器時 `machines` 陣列提供各機器連線狀態。
  - `hc run --on <machine>` 與 `hc exec --on <machine>` 支援 `--on`；`hc read`、`hc keys`、`hc kill`、`hc rm` 皆直接接受 `address`（`<id>` 或 `<machine>/<id>`）。
  - `hc server status --json` 成功時退出碼 0 並回傳 `StatusResult`（含正整數 `pid` 與非空字串 `version`）；錯誤回應亦可能為合法 JSON，故所有探測皆須同時驗證**指令退出碼 == 0**、**必要欄位存在**與**型別正確**。在唯讀環境 `hc server status` 亦可能觸碰啟動鎖，故 `--dry-run` 不呼叫任何 `hc` 子命令。
  - `hc machine add --name <name> --via '<cmd>'` 會將遠端 shell 命令列作為最後一個引數傳給 `<cmd>`（例如 `docker exec -i ... <container> sh -c` 或跨主機 `docker -H ssh://<host> exec -i ... <container> sh -c`），完全不需容器內 `sshd`。
- `herdr-core` endpoint 優先順序：`HC_SOCKET`（或 `config.toml` 的 `socket`）> `$XDG_RUNTIME_DIR/herdr-core/<session>.sock` > `/run/user/<uid>/herdr-core/<session>.sock`（若目錄存在）> `$XDG_STATE_HOME/herdr-core/<session>/<session>.sock`。受管機器在進入 `common_init` 前即固定 `HC_SESSION=default`、固定 `XDG_CONFIG_HOME=/opt` 與 `XDG_STATE_HOME=/opt/nvim-state`、清空 `HC_SOCKET` 與 `XDG_RUNTIME_DIR`，並交由 `hc` 自行管理 socket 與 holder 生命週期，不手動刪除 `*.sock`。
- 既有容器環境共用 `XDG_CONFIG_HOME=/opt`、`XDG_DATA_HOME=/opt/nvim-data`、`XDG_STATE_HOME=/opt/nvim-state`、`XDG_CACHE_HOME=/opt/nvim-cache`，其中 `opencode`（`/opt/nvim-state/opencode`）與 `nvim`（`/opt/nvim-state/nvim`）共用命名 volume `opencode_nvim_state:/opt/nvim-state`。
- `smarzban/herdr-file-viewer`（Rust 1.96+）獨立執行時自動讀取 `$XDG_CONFIG_HOME/herdr-file-viewer/config.toml`（現有 `config/herdr/file-viewer.toml` 未設 `open_direction`，預設為 `right`），並支援非 TTY 的 `--open-direction` 查詢；`optioni/herdr-openspec`（Rust 1.88+）以 `herdr-openspec ui` 獨立啟動 TUI，無 TTY 時輸出 `not a terminal` 並回傳退出碼 `3`。

## Goals / Non-Goals

**Goals:**
- 以可重現、SHA-256 校驗的方式在 builder stage 安裝固定版 `herdr-core`（`hc`），並從固定 commit 編譯抽出 `herdr-file-viewer` 與 `herdr-openspec` 兩個 stripped binary 至 `/usr/local/bin`；當 `INSTALL_HERDR=false` 時零下載、零編譯、零 layer 殘留。
- 完全移除舊版 `herdr`（不保留向後相容）與映像內 `openssh-server`（`sshd`）/ `INSTALL_SSHD`，常駐機器模式改採 `hc machine add --via 'docker exec -i ... sh -c'`（保留 `openssh-client`）。
- 確保常駐入口於 `common_init` 前固定環境並驗證 `hc` 與 `HOST_UID`，互動入口於唯讀 state 時降級不鎖死 shell，所有 Core 查詢皆通過退出碼與 JSON schema/型別檢核。
- 以嚴格鎖順序（先機器鎖，再依字典序鎖定涉及之 volume）與動態共用清單 + 雙標籤歸屬檢核防護所有 `start`/`replace`/`--fresh`（含容器已不存在與 `--no-state`）。
- 將 `scripts/init-workspace.sh` 重構為具完整預檢（嚴格 `hc 0.1.23` schema 驗證與經由目標 Core 的工具路徑解析）、兩階段跨 `cwd` 原子清除再建立、雙層逾時與剩餘時間預算之 OpenSpec 導覽、單一可互通核心鎖（`flock` / `python3 fcntl.flock` 鎖定同一鎖檔並涵蓋整個臨界區）與零副作用 `--dry-run` 的初始化腳本。

**Non-Goals:**
- 不保留舊版 `herdr` 指令、`/opt/herdr`、`HERDR_ENV`、`--workspace` 或舊版 `/opt/herdr` volume 相容層。
- 不在容器內安裝 Herdr App（桌面 GUI）或 `openssh-server`（`sshd`）。
- 不移植 `herdr-last` 與 `herdr-pane-id`，不從原始碼編譯 `herdr-core`。
- 不提供跨多台不同 client 同時對同一遠端機器執行 `init-workspace.sh` 的分散式鎖。

## Decisions

### 決策 1：使用官方固定版本與 SHA-256 校驗安裝 `herdr-core`，並讓 `INSTALL_HERDR=false` 完全零下載編譯

- **做法**：
  - 在 `docker-bake.hcl` 以 `HERDR_CORE_VERSION`（`0.1.23`）、`HERDR_CORE_SHA256_LINUX_X86_64`、`HERDR_CORE_SHA256_LINUX_AARCH64` 取代舊版 `HERDR_VERSION` / `HERDR_SHA256_*`，移除 `HERDR_LAST_REF`、`HERDR_PANE_ID_REF` 與 `INSTALL_SSHD`（同步自 `Makefile` 與 `scripts/smoke-test.sh` 移除 `INSTALL_SSHD`）。
  - 在 `agent/Dockerfile` 將 `herdr-plugins-builder` 重命名為 `herdr-builder`，傳入 `ARG INSTALL_HERDR`：
    - 預建空輸出目錄 `/herdr-install/usr/local/bin` 與 `/herdr-install/opt`。
    - 僅當 `[ "${INSTALL_HERDR}" = "true" ]` 時：
      1. 下載 `https://releases.herdr.dev/core/${HERDR_CORE_VERSION}/herdr-core-linux-${herdr_arch}.tar.gz`，以 `sha256sum -c` 校驗後解壓 `herdr-core` 至 `/herdr-install/usr/local/bin/herdr-core` 並建立相對符號連結 `hc -> herdr-core`；先備份再嘗試 `strip`，若 `strip` 後 `herdr-core --version` 失敗則還原原檔。
      2. 分別對 `optioni/herdr-openspec`（`HERDR_OPENSPEC_REF`）與 `smarzban/herdr-file-viewer`（`HERDR_FILE_VIEWER_REF`）以 `git init` + `fetch --depth 1` + `checkout --detach FETCH_HEAD` 抓取固定 commit，使用 BuildKit cargo cache mount 執行 `cargo build --release --locked`，`install -Dm755` + `strip` 至 `/herdr-install/usr/local/bin/{herdr-openspec,herdr-file-viewer}`，檢查 `ldd` 並清除 `/tmp` 原始碼。
      3. 將 `config/herdr-core/config.toml` 與 `config/herdr/file-viewer.toml` 安裝至 `/herdr-install/opt/herdr-core/config.toml` 與 `/herdr-install/opt/herdr-file-viewer/config.toml`（檔案 `0644`，目錄 `0755`）。
    - 當 `INSTALL_HERDR != "true"` 時，builder 不執行下載與編譯，輸出空目錄。
  - Runtime stage 執行單一 `COPY --from=herdr-builder /herdr-install/ /`（零 layer 殘留），建立預設目錄 `/workspaces`（`0777`），移除 `openssh-server` 安裝區塊（保留 `openssh-client`）、`_herdr` zsh completion、`HERDR_CONFIG_PATH`、`alias herdr` 與 `config/herdr/herdr.toml`，並移除 `CMD ["herdr"]`。

### 決策 2：XDG 設定、環境先固定再 `common_init`、雙向 UID 修復與交由 `hc` 管理 Socket

- **設定檔（`XDG_CONFIG_HOME=/opt`）**：
  - `/opt/herdr-core/config.toml`：`shell = ["/bin/zsh", "-l"]`；`/opt/herdr-file-viewer/config.toml` 自 `config/herdr/file-viewer.toml` 複製。
  - 在 `agent/lib/common.sh` 移除 `patch_herdr_wrapper()`、`/opt/herdr` 與 `CODING_AGENT_KEEP_ROOT`。
- **交由 `hc` 自行管理 Socket**：不手動執行 `find ... -name '*.sock' -delete`。
- **環境固定與權限準備的嚴格順序（避免改錯掛載或唯讀鎖死）**：
  - 兩個 Herdr entrypoint 皆於呼叫 `common_init "$@"` **之前**完成環境固定與前置檢核：
    - `agent/herdr-remote-entrypoint.sh`：先檢查 `/usr/local/bin/hc` 存在 → 若 `CODING_AGENT_AS_HOST_USER=true` 立即拒絕空值/無效/`HOST_UID=0`/`HOST_GID=0` → 固定 `export HC_SESSION=default XDG_CONFIG_HOME=/opt XDG_STATE_HOME=/opt/nvim-state` 與 `unset HC_SOCKET XDG_RUNTIME_DIR` → `export CODING_AGENT_PREPARE_HC_STATE=true` → `export CODING_AGENT_HC_STATE_STRICT=true`（失敗時直接退出 1）→ 最後才呼叫 `common_init "$@"`。
    - `agent/herdr-entrypoint.sh`：先固定 `export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}" XDG_STATE_HOME="${XDG_STATE_HOME:-/opt/nvim-state}"` 與 `unset XDG_RUNTIME_DIR` → 僅當 `$# -eq 0` 且 `command -v hc >/dev/null 2>&1` 時設定 `export CODING_AGENT_PREPARE_HC_STATE=true` 與 `export CODING_AGENT_HC_STATE_STRICT=false`（若掛載唯讀或權限修復失敗，僅記警告至 stderr 並降級續行進入 `zsh -l`，絕不在 `set -e` 下鎖死 shell）；自訂指令（`$# -gt 0`）或無 `hc` 時設 `CODING_AGENT_PREPARE_HC_STATE=false`。
  - 在 `agent/lib/common.sh`：
    - 修正兩處 `chmod -R 0777 /opt/nvim-state`（行 217 與 237）為僅非遞迴 `chmod 0777 /opt/nvim-state`，遞迴修復限縮於 `/opt/nvim-state/nvim` 與 `/opt/nvim-state/opencode`，絕不觸碰 `/opt/nvim-state/herdr-core`；確保 `/opt/herdr-core` 與 `/opt/herdr-file-viewer` 具 `a+rX`。
    - 僅當 `CODING_AGENT_PREPARE_HC_STATE=true` 時執行 Core state 準備（於 `prepare_host_user()` 尚未 `exec gosu` 前針對 `$HOST_UID:$HOST_GID`，或未啟用 host-user 維持 root 時針對 `0:0`）：對 `${XDG_STATE_HOME}/herdr-core` 與其既有 `<session>/` 子目錄執行 `mkdir -p`、`chown -R` 與 `chmod 0700`（雙向 `root ↔ host-user` 切換皆涵蓋）。若任何一步失敗：`CODING_AGENT_HC_STATE_STRICT=true` 時回傳非零中止；`false` 時輸出警告並回傳 0 交由互動入口降級。
- **Host-user 嚴格驗證**：`setup_host_user()` 以使用者名稱執行 `exec gosu "$HOST_USER" "$0" "$@"` 保留 supplementary groups；`herdr-remote-entrypoint.sh` 於 `common_init` 後驗證 `id -u == HOST_UID`、`id -g == HOST_GID`、`id -un == HOST_USER` 及 `/var/run/docker.sock` 對應 `HOST_DOCKER_GID` 存在於 `id -G`。
- **掛載矩陣（針對 `/opt/nvim-state/herdr-core`）**：
  - 本機互動容器（`coding-agent.zsh`）：`opencode_nvim_state:/opt/nvim-state` + `--mount type=tmpfs,destination=/opt/nvim-state/herdr-core` + `-e XDG_STATE_HOME=/opt/nvim-state`。
  - 常駐機器持久化模式（`herdr-machine.sh` 預設）：經雙標籤與無他容器掛載驗證的專屬 volume `-v "${STATE_VOLUME}:/opt/nvim-state/herdr-core"` + `-e XDG_STATE_HOME=/opt/nvim-state -e HC_SESSION=default -e HC_SOCKET= -e XDG_RUNTIME_DIR=`。
  - 常駐機器 `--no-state` 模式：不建立、不掛載、不刪除任何 state volume（與 `--fresh` 同時指定時退出 2 拒絕）。

### 決策 3：本機互動入口（`agent/herdr-entrypoint.sh`）預設啟動與自訂 CMD 透傳

- **做法**：
  - `agent/Dockerfile` 保留 `ENTRYPOINT ["/usr/local/bin/herdr-entrypoint"]`，移除 `CMD ["herdr"]`。
  - `$# -eq 0`（預設啟動）：若 `[ -n "${WORKSPACE_FOLDER:-}" ] && [ -d "$WORKSPACE_FOLDER" ]` 則 `cd "$WORKSPACE_FOLDER"`（否則保留原目錄）；若 `command -v hc` 可用則以 `timeout 5 hc server start` 啟動背景核心（失敗或逾時僅印警告並降級）；接著 `exec zsh -l`。
  - `$# -gt 0`（自訂指令）：完全跳過 `cd "$WORKSPACE_FOLDER"`、Core state 操作與 `hc server start`，保留呼叫者工作目錄直接 `exec "$@"` 並回傳原始退出碼。

### 決策 4：無 `sshd` 常駐機器模式（`herdr-remote-entrypoint.sh` + `scripts/herdr-machine.sh`）

- **做法**：
  - **統一健康探測驗證函式**：無論是 `herdr-remote-entrypoint.sh` 或 `herdr-machine.sh`，驗證 `hc server status --json` 皆同時檢查：(1) 指令退出碼 == `0`；(2) stdout 為合法 JSON object；(3) `pid` 為非 bool 正整數、`version` 為非空字串且無 `error` 物件。
  - `agent/herdr-remote-entrypoint.sh`：
    - 移除全部 `sshd` 與 `CODING_AGENT_KEEP_ROOT` 邏輯；先做 `hc` / `HOST_UID` 檢查與環境固定再呼叫 `common_init "$@"`，並於降權後二次驗證 UID/GID/帳號名/docker 群組。
    - 於 `WORKSPACE_FOLDER`（若存在）執行 `timeout 5 /usr/local/bin/hc server start`，於 10 秒期限內輪詢 `timeout 2 /usr/local/bin/hc server status --json`（須通過嚴格退出碼+schema 驗證；失敗時印出 `${XDG_STATE_HOME}/herdr-core/default/core.log` 後退出 1）。
    - `TERM`/`INT` trap 執行 `timeout 8 /usr/local/bin/hc server stop`，依實際退出碼區分印出優雅停止（退出 0）或逾時/失敗警告與 rc（退出非零）。
    - 前景健康監控迴圈每 5 秒（`sleep 5 & wait $!`）執行嚴格探測；連續失敗達 3 次（15 秒寬限，平滑度過 `hc server restart`）即印出 `core.log` 尾端並以非零退出交由 Docker `--restart unless-stopped` 自動復原。
  - `scripts/herdr-machine.sh`：
    - 移除所有 SSH/port/`INSTALL_SSHD` 參數與檢查；`--build` 改執行 `make build-coding-agent CODING_AGENT_IMAGE="$IMAGE"`；在停止/替換既有容器**之前**先驗證新映像包含 `/usr/local/bin/hc`；`start --no-state --fresh` 視為不相容參數以退出碼 2 拒絕。
    - **前置依賴檢核與跨平台探測**：任何變更前均檢查 `docker` 與 `python3` 可用性（`python3` 為跨平台單調時鐘 `run_with_timeout`、JSON schema 檢核與 macOS `fcntl.flock` 的必要依賴，不依賴 GNU `timeout`）。
    - **固定取鎖順序與單進程持鎖 + 子程序關 FD（區分本機腳本互斥與已送出請求）**：在每 UID `0700` 私有目錄統一透過 `python3` 以 `O_NOFOLLOW` 開啟目錄 FD 並先以 `fstat` 驗證 `S_ISDIR` 與擁有者 UID 後再 `fchmod(0700)`，再以 `dir_fd` + `O_NOFOLLOW` 開啟 `.lock` 檔驗證 `S_ISREG` 與擁有者後取得作業系統核心 `fcntl.flock(2)`（與 `flock(1)` 完全互通），透過 `os.dup2` + `os.set_inheritable(..., True)` + `os.execve` 交由**執行臨界區變更的 shell 進程本身直接持有鎖 FD**（機器鎖 FD `9`、排序後 volume 鎖 FD `10+`），並於呼叫每個外部命令（`docker`、`python3`、`make` 等）時關閉子程序所持鎖 FD 副本（`9>&- 10>&- ...`）。本鎖保證**本機腳本層級互斥**（同一時刻至多一個腳本實例發送指令；若腳本遭 `SIGKILL` 則不再發出後續命令且核心立即釋鎖、殘留子程序不持鎖）；對於 `SIGKILL` 前已被 Docker daemon 接收而延遲生效的請求，下一次執行一律於取鎖後重新 `docker inspect` / `docker volume inspect` 取得當下實際狀態再行預檢與處理。依固定順序取鎖：
      1. 先取得機器鎖 `machine-<encoded_NAME>.lock`。
      2. 在機器鎖內，從目標容器（若存在）`docker inspect` 實際 `/opt/nvim-state/herdr-core` 掛載名 `A`，並收集本次操作涉及的候選 state volume 名稱（含既有掛載 `A` 與新指定目標 `B`），去重後依字典序逐一取得 `volume-<encoded_VOL>.lock`。
    - **動態共用清單、先全量非破壞性預檢再破壞性變更（適用於 `start`、`--replace`、`--fresh`）**：
      - 動態清單含內建與解析後之 `NVIM_DATA_VOLUME`、`NVIM_STATE_VOLUME`、`NVIM_CACHE_VOLUME`（含 `HERDR_MACHINE_NVIM_*_VOLUME` 覆寫值）及 `AGENT_VOLUMES`。
      - **非破壞性預檢階段（在停止任何容器或刪除任何 volume 之前完成全部驗證）**：
        - `start` / `start --fresh`：驗證新映像含 `/usr/local/bin/hc`、host-user UID 非 0、機器名合法；驗證所有候選 volume（既有掛載 `A` 若有，以及目標 `B` 若非 `--no-state`）皆不在動態共用清單中、凡已存在者皆具 `herdr.machine.name=$NAME` + `herdr.machine.role=core-state` 雙標籤且無其他容器（`$NAME` 以外）掛載。若 `A` 合法而 `B` 不合法（或任何一項檢核失敗），立即報錯退出 1，**既有容器與 `A` 皆完整保留不被停刪**！
        - `stop --fresh`：在停止或移除既有容器**之前**，先解析待刪候選 volume（容器存在時取其實際 `/opt/nvim-state/herdr-core` named volume 掛載 `A`，`--no-state` 則為空；容器已不存在時，若顯式指定 `HERDR_MACHINE_STATE_VOLUME` 則檢核該指定 volume，否則以雙標籤 `docker volume ls` 查詢：0 個為空、1 個取該候選、>1 個歧義拒絕），並完成非共用、雙標籤與無他容器掛載檢核；任一檢核失敗即中止退出 1，不停止或移除容器。
      - **破壞性執行階段（僅於全量預檢通過後執行）**：
        - `stop` / `start --replace` / `start --fresh`：先優雅停止（`docker stop -t 10 "$NAME"`）再移除容器（`docker rm -f "$NAME"`）。
        - 分離純狀態回傳 helper `cleanup_machine_state_volumes()`（**絕不自行 `exit 0`**）：對預檢通過之待刪 volume 清單（`stop --fresh` 為 `A` 或單一標籤候選；`start --fresh` 為既有 `A` 及已存在之 `B`）執行 `docker volume rm`，0 個待刪或全部刪除成功回傳 `0`，任何 `docker volume rm` 失敗皆如實報錯並回傳 `1`。
        - 外層 **`stop --fresh`**：以 `cleanup_machine_state_volumes()` 回傳碼結束（0 或非零）。
        - 外層 **`start --fresh`**：若清理回傳非零則中止退出 1；若回傳 `0`（包含全新部署查無舊 volume 時）則**繼續執行後續流程**，帶雙標籤建立全新 `B` 並啟動新容器！
    - **機器名稱驗證與統一 `container_exec_args()`**：支援 `--machine-name`（驗證 `^[a-z0-9][a-z0-9_-]{0,31}$` 且非 `^t[0-9]+$`）；`container_exec_args()` 以 shell-safe quoting 統一產生 `-e XDG_CONFIG_HOME=/opt -e XDG_STATE_HOME=/opt/nvim-state -e HC_SESSION=default -e HC_SOCKET= -e XDG_RUNTIME_DIR=`（host-user 時加上 `-u "$hc_user" -e HOME="$hc_home"`），共用至 `start` 探測（以 `python3` 單調時鐘 20.0 秒總期限與每次跨平台 `run_with_timeout 3` 嚴格 JSON 檢核，不依賴 GNU `timeout`）、`status`（人讀 `hc server status`）、`shell`（`-it`）與 `--via` 連線輸出（嚴格 `-i` 無 TTY、無額外 stdout，含本機 `docker exec -i` 與跨主機 `docker -H ssh://<docker-host> exec -i`）。

### 決策 5：`scripts/init-workspace.sh` 依 `hc 0.1.23` 實測 CLI 重構

- **做法**：以 `HC_BIN="${HC_BIN_PATH:-hc}"` 取代 `HERDR_BIN`（移除 `--workspace`）：
  1. **參數解析**：`-h`/`--help` 退出 0；單獨 `--force`（未搭 `--reset`）或未知參數（含 `--workspace`）退出 2；保存 `ORIG_HC_SESSION="${HC_SESSION:-default}"` 後套用 `--session` 至 `HC_SESSION`。
  2. **Agent 靜默與零副作用 `--dry-run`**：Agent 環境日誌寫入 `/tmp/init-workspace-agent-<ts>-<pid>.log`；`--dry-run` 優先輸出條件式預覽且**零呼叫任何 `hc` 子命令**。
  3. **前置依賴檢核 + 單進程持鎖 + 子程序關 FD 之可互通核心鎖（區分本機腳本互斥與已送出請求）**：
     - 任何變更前先檢核 `hc`（非 dry-run）與 `python3`（逾時、JSON schema 檢核與跨平台鎖必要依賴；缺失即明確報錯退出 1）。
     - 於每 UID `0700` 私有目錄 `${XDG_RUNTIME_DIR:-/tmp/init-workspace-locks-$(id -u)}` 使用安全編碼之鎖檔 `<encoded_key>.lock`（`local:${HC_SESSION:-default}` 或 `remote:${MACHINE}`）。
     - 統一由 Bash 參數解析後以 `exec python3 -` 原地替換為單一編排進程，於該進程內安全開啟鎖目錄（`O_RDONLY | O_DIRECTORY | O_NOFOLLOW` + `fstat` 驗證擁有者 UID 後再 `fchmod(0700)`）與 `.lock` 檔（`dir_fd` + `O_NOFOLLOW` + `fstat` 驗證 `S_ISREG` 與擁有者），取得作業系統核心 `fcntl.flock(fd, LOCK_EX | LOCK_NB)`（與 `flock(1)` 完全互通）並置於 FD `9` 且設 `O_CLOEXEC`（`os.set_inheritable(9, False)`）——執行臨界區的單一進程本身即為唯一持鎖者，無父子分離亦不經 re-exec。
     - **關閉所有外部子程序之鎖 FD 副本**：FD `9` 具 `O_CLOEXEC` 且所有外部命令（`hc` 等）皆以 `subprocess.Popen(..., close_fds=True)` 啟動，確保子程序絕不繼承鎖 FD。
       - **互斥與完成語意界線**：核心鎖保證**本機腳本層級互斥**（正常完成之併發呼叫嚴格序列化並收斂一致；若實例遭 `SIGKILL` 則不再發出後續變更且核心立即釋鎖、殘留子程序無法佔鎖）。下一次執行取鎖後永遠依當下**已觀測到**的 `hc ls --all --json` 狀態執行預檢與處理；但 `hc` 不提供在途遠端請求取消或交易圍欄，若 `SIGKILL` 前已在途之請求於新一輪預檢**之後**才於 Core 生效，則無法於預檢當下阻斷，改由最終快照檢查（檢驗實際受管 terminals 是否符合目標 `cwd` 與預期集合，發現異常即標記 `HAS_ERROR=true` 回傳非零）或下次執行偵測回報。
     - 預設逾時 `INIT_WORKSPACE_LOCK_TIMEOUT=30` 秒，逾時輸出鎖路徑並退出 1。僅保證單 client 內序列化。
  4. **跨平台（Linux + macOS）單調時鐘絕對截止時間逾時包裝 + 嚴格 `hc 0.1.23` Schema/型別檢核**：
     - **跨平台 `run_with_timeout()`（不依賴 GNU `timeout`，傳入絕對單調截止時間且以 wrapper 逾時旗標為準）**：統一由 `python3` 以 `time.monotonic()` 實作，支援傳入絕對單調截止時間 `--deadline <monotonic_float>`（與單次上限 `--call-timeout` 取較早值 `effective_end = min(hard_deadline, now + call_timeout)`，消除 wrapper 啟動時間漂移）。在呼叫 `subprocess.Popen` **之前**必須重新讀取 `now = time.monotonic()`，若 `now >= effective_end` 則**直接回傳退出碼 `124` 且不啟動子程序**（避免過期後仍將 `hc keys` 送往 Core）。未過期時排程 `term_at = max(now, effective_end - min(grace, effective_end - now))`，於獨立 process group（`start_new_session=True`, `close_fds=True`）啟動外部命令；一旦達 `term_at` 送出 `SIGTERM` 即設 `timed_out = True`，僅等待剩餘 `max(0.0, effective_end - time.monotonic())` 即於 `effective_end` **送出 `SIGKILL`** 並於作業系統回收（`waitpid`）後返回（區分「截止時送出 `SIGKILL`」與「受 OS 排程影響之實際回收返回」）。**只要 `timed_out == True`，一律回傳退出碼 `124` 觸發對帳**，即使子程序收到 `SIGTERM` 後在寬限內自行以退出碼 `0` 結束亦絕不採信該 `0`。
     - **`hc_json()`**：透過 `run_with_timeout 3` 執行，同時要求 `exit_code == 0`、合法 JSON object、無 `error` 鍵，且通過依實測 `hc 0.1.23` CLI 輸出定義之型別與列舉驗證：
       - `server status`：`pid` 為非 bool 正整數、`version` 為非空字串。
       - `ls --all`：`terminals` 為 list、`hidden_finished` 為非 bool 非負 int；`machines` 若存在必為 list（`--on <machine>` 時必存在且必含 `name == MACHINE` 與 `state == "connected"` 的項目；本機無遠端機器時允許省略）；每筆摘要項必含 `address`（非空字串）、`state`（嚴格屬於 `{"live", "finished"}`）、`cwd`（字串），`name` 若存在必為 `None` 或字串（未命名時允許省略），`labels` 若存在必為 key/value 皆為字串的 dict；每筆 `MachineView` 必含 `name`（非空字串）與 `state`（嚴格屬於 `{"connecting", "connected", "needs_login", "unreachable"}`）。
       - `get <address>`（於 `hc ls --all --json` 摘要省略 `labels` 時，對符合受管名稱之候選記錄補查完整 `Terminal` 物件）：必含相符 `address`、`name` 鍵（**鍵必存在**，值為 `None` 或字串）、`state ∈ {"live", "finished"}`、`cwd`（字串）與 `labels`（key/value 皆為字串的 dict）。
     - 失敗重試一次；仍失敗時絕不視為空清單或無關項目，立即中止於變更前（零 `kill`/`rm`/`run`）並退出 1。
  5. **經由目標 Core 之結構化絕對路徑探測 + 整組預檢 + 兩階段重建 + 分離式逾時對帳**：
     - **結構化工具探測（經由目標 Core、正規化絕對路徑、完整 JSON 驗證）**：無論本機或 `--on <machine>`，一律以 `run_with_timeout 7 hc exec [--on "$MACHINE"] --cwd "$CWD" --timeout 5 -- python3 -c '...'`（不使用 `sh -lc`，忠實繼承 Core 實際 `PATH` 與目標 `$CWD`）於目標 `$CWD` 內確認目錄存在，將每個候選工具的搜尋結果（含相對路徑如 `bin/tool`）正規化為**絕對路徑**（`os.path.realpath`/`os.path.abspath`）並驗證為可執行檔（`os.path.isfile` + `os.X_OK`），回傳單一完整 JSON `{"cwd_ok": true, "tools": {"opencode": "/abs/path" | null, ...}}`。若本機外層逾時、非零退出、JSON 殘缺或缺任一預期工具鍵，即視為**整次探測失敗**，於任何 `kill`/`rm`/`run` 之前中止退出 1（絕不誤判成工具缺失而刪除舊 terminal）！
     - **預檢階段（零變更）**：
       1. 確認 `hidden_finished == 0` 且探測回報 `cwd_ok == true`（否則中止退出 1）。
       2. 掃描全部 6 項受管名稱之 `live` 與 `finished` 歸屬（`labels.managed_by == "init-workspace"` 且正規化 `cwd` 符 `$CWD`）。
       3. 若存在任一跨 `cwd` 或非受管衝突且未帶 `--reset --force` → 列出全部衝突中止退出 1。
       4. 若帶 `--reset --force` 且存在任一跨 `cwd` 衝突屬於：(a) 受保護同本機同 session 呼叫者（`MACHINE == ""` + `HC_SESSION == ORIG_HC_SESSION` + `address == $HC_TERMINAL_ID`），或 (b) 其目標工具於目標 Core 缺失而無法替換 → **直接於預檢中止退出 1**（絕不留下混合 `cwd` 或偽裝退出 0）。
     - **分離式本機逾時對帳（`hc kill` vs `hc rm` vs `hc run`）**：
       - 所有外部變更與快照呼叫皆經 `run_with_timeout`（`kill`/`rm`/`ls` 總預算 `5.0s`，`run` 總預算 `10.0s`）。
       - 若發生本機逾時（`exit_code == 124`，遠端結果未知），不假設未發生亦不盲目重送 `hc run`，立即重查完整 `hc_json ls --all --json`（須通過 schema 檢核且 `hidden_finished == 0`）依各操作獨立判定：
         - **`hc kill <address>` 逾時對帳（分兩條分支）**：
           - 分支 A（原 `<address>` 已自完整清單消失）：清除已完成，**直接跳過 `hc rm`** 進入下一項（避免對已消失 address 呼叫 `rm` 誤報失敗）。
           - 分支 B（原 `<address>` 仍存在且已轉為 `state == "finished"`）：`kill` 成功，接續對該記錄執行 `hc rm <address>`。
           - 分支 C（原 `<address>` 仍為 `state == "live"` 或無法查詢）：判定 `kill` 失敗。
         - **`hc rm <address>` 逾時對帳**：僅在完整目標清單（`hidden_finished == 0`）中確認原 `<address>` **已完全消失** → 判定 `rm` 成功（否則判定 `rm` 失敗，跨 `cwd` 中止階段二、同 `cwd` 禁止該名稱重 `run`）。
         - **`hc run --bg --name <name>` 逾時對帳**：於啟動前先記錄既有 `address` 集合；逾時重查時，僅當目標清單出現 `state == "live"`、`name == <name>`、`labels.managed_by == "init-workspace"`、`labels.role == <role>`、正規化 `cwd` / `labels.workspace_cwd == $CWD` 且其 `address` **不在啟動前集合內**（確為本次新建實例）→ 判定 `run` 成功不再重送；否則標記 `HAS_ERROR=true` 且絕不盲目重送 `hc run`。
     - **階段一（Clear Phase）**：對全部待清理項目（同 `cwd` 受管 `finished`、或 `--reset` 需重建且工具可用之項目，排除同 `cwd` 受保護呼叫者）執行 `run_with_timeout 5 hc kill <address>`（若 `live`）→ 單調時鐘輪詢等待 `state == "finished"`（最多 5 秒；若已消失則跳過 `rm`）→ 僅於記錄仍存在且為 `finished` 時執行 `run_with_timeout 5 hc rm <address>`（逾時依上述分別對帳）。**若任一跨 `cwd` 衝突項目於階段一清除失敗或無法對帳，立即中止不進入階段二**（零新 `cwd` terminal 建立，退出 1）；同 `cwd` 個別項目清除失敗則禁止對該名稱執行 `hc run` 並設 `HAS_ERROR=true`。
     - **階段二（Create Phase）**：對未 live 且工具可用的受管項目，以預檢解析出的**絕對路徑**執行 `run_with_timeout 10 hc run --bg --no-parent --no-notify --name <name> --cwd "$CWD" --label managed_by=init-workspace --label role=<role> --label workspace_cwd="$CWD" -- "$RESOLVED_BIN" ...`；**預設 `shell` 項目則以無 argv 的 `run_with_timeout 10 hc run --bg --no-parent --no-notify --name shell --cwd "$CWD" --label ...` 啟動**，使其套用目標 Core `config.toml` 的 `shell = ["/bin/zsh", "-l"]` 設定（工具缺失者警告降級；單項失敗或逾時對帳未啟動設 `HAS_ERROR=true` 並繼續其餘項目）。
  6. **單調時鐘絕對截止時間之目標 cwd OpenSpec 導覽**：
     - 當 `OPENSPEC_AUTO_OPEN=true` 時：透過目標 Core 執行 `run_with_timeout --call-timeout 7 hc exec [--on "$MACHINE"] --cwd "$CWD" --timeout 5 -- "$RESOLVED_OPENSPEC_BIN" list --json`（同時受本機單調時鐘總預算 `7.0s` 與遠端 `--timeout 5` 限制）解析 `changes` 陣列長度。
     - 僅當 `active_count > 0` 時，以 `time.monotonic()` 一次算定整段**絕對單調截止時間** `hard_deadline = time.monotonic() + 10.0`（將同一個 `hard_deadline` 浮點值直接傳入每次 `run_with_timeout --deadline "$hard_deadline" --call-timeout 3.0`，不重算相對預算亦不累積 wrapper 啟動時間）；若 `time.monotonic() >= hard_deadline` 立即停止，於截止時間到達時送出 `SIGKILL` 並待作業系統回收後返回。輪詢中若偵測 terminal 已結束或 `hc read` 連續失敗即提早退出。導覽逾時或失敗時輸出警告並設 `HAS_ERROR=true`，不阻塞 `git` / `shell` 建立且正常釋放鎖。
  7. **最終快照與嚴格一致性核對**：透過與預檢相同的嚴格 `hc_json ls --all --json`（`run_with_timeout --call-timeout 5`，要求 exit 0、schema/型別完整、目標機器 `connected`（若 `--on`）與 `hidden_finished == 0`）輸出精簡快照並核對受管集合是否符合目標 `cwd` 與預期狀態（含偵測先前遭 `SIGKILL` 實例之延遲生效項目）；若最終快照無法取得或未通過檢核（即使前述所有 `hc run` 皆成功），明確回報「結果未驗證」並退出 1；若 `HAS_ERROR=true` 或核對發現異常亦印出未完整摘要並退出 1。

### 決策 6：週邊整合（`install_skills.sh`、`nvim-clipboard.lua`、`smoke-test.sh`）

- **`agent/install_skills.sh`**：在 `command -v hc` 可用時於 `~/.agents/skills/herdr-core` 同目錄以 `mktemp` 寫入 `hc --skill`、驗證非空後原子 `mv` 至 `~/.agents/skills/herdr-core/SKILL.md`，成功後移除 `~/.agents/skills/herdr`；無 `hc` 時安全跳過不中斷後續技能安裝。
- **`patch/nvim-clipboard.lua`**：移除 `HERDR_ENV`，改僅在 `vim.env.HC_TERMINAL_ID` 非空時啟用 OSC 52 copy-only provider。
- **`scripts/smoke-test.sh`**：移除 `INSTALL_SSHD`，改以 `dpkg-query -W -f='${Status}\n' openssh-server` 斷言未處於 `install ok installed` 且 `! command -v sshd`、`command -v ssh`；自 `docker-bake.hcl` 讀 `HERDR_CORE_VERSION`，於 `INSTALL_HERDR=true` 驗證 `herdr-core --version` / `hc --version` 精確等於 `hc ${HERDR_CORE_VERSION}`、symlink、`! command -v herdr`、兩份設定檔存在、`herdr-file-viewer --open-direction` 預設 `right` 與覆寫 `down` 皆生效、`herdr-openspec ui </dev/null` 在 `set -e` 下安全捕捉退出碼 `3` 與 `not a terminal`；於 `INSTALL_HERDR != "true"` 以 `[ ! -e ] && [ ! -L ]` 驗證四檔/連結與兩設定目錄全數不存在。

## Risks / Trade-offs

- **[Risk] `strip` 可能損壞靜態連結的 `herdr-core` ELF 二進位檔** → Mitigation：於 `herdr-builder` 先備份再 `strip`，隨即以 `herdr-core --version` 驗證，失敗自動還原原檔，並於 `smoke-test.sh` 再次驗證。
- **[Risk] `herdr-file-viewer` 或 `herdr-openspec` 在 slim runtime 缺少動態連結庫** → Mitigation：於 `herdr-builder` 檢查 `ldd` 並於實際 `node:26-trixie-slim` runtime 執行兩支 binary 驗證（含 `amd64` 與 `arm64` 建置檢查）。
- **[Risk] 透過 `docker -H ssh://<host> exec -i ... sh -c` 跨主機連線時，若 SSH 帳號無 Docker daemon 權限會失敗** → Mitigation：於 `README.md` 與 `herdr-machine.sh` 輸出明確說明 SSH 帳號須具備目標 Docker daemon 存取權限。
- **[Risk] 缺少 `flock` 與 `python3` 之極端環境下無法取得核心互斥鎖** → Mitigation：Linux 映像檔與 macOS 皆具備 `flock` 或 `python3`（共用 kernel `fcntl.flock` 鎖定同一檔案且進程結束自動釋放），若兩者皆不存在則明確報錯退出 1，杜絕不同後端各自鎖不同目標的競態。

## Migration Plan

1. 確認並鎖定 `herdr-core` `0.1.23` 雙架構 tarball URL、解壓內容與 SHA-256，更新 `docker-bake.hcl`、`Makefile`、`agent/Dockerfile`、設定檔（新增 `config/herdr-core/config.toml`、移除 `config/herdr/herdr.toml`）與 `scripts/smoke-test.sh`。
2. 更新 `agent/lib/common.sh`、`agent/herdr-entrypoint.sh`、`agent/herdr-remote-entrypoint.sh`、`agent/install_skills.sh` 與 `patch/nvim-clipboard.lua`。
3. 更新 `scripts/coding-agent.zsh`、`scripts/herdr-machine.sh`、重寫 `scripts/init-workspace.sh`，並更新 `README.md`。
4. 執行完整靜態檢查、雙模式建置（預設與 `INSTALL_HERDR=false` 含匯出 layer 檢查）、尺寸預算、smoke test、本機互動生命週期測試、無 `sshd` 常駐機器與 `--via` 整合測試、以及 `init-workspace.sh` 完整邊界測試。
5. **回滾**：若需退回舊版，透過 git revert 回復本次變更並重新執行 `make build-coding-agent` 即可。
