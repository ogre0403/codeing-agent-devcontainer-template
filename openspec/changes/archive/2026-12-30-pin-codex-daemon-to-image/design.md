# Design

## Context

動機與問題背景見 `proposal.md`，外部可觀測行為契約見 `specs/codex-runtime/spec.md` 與 `specs/coding-agent-launcher/spec.md`（Modified Capability）。目前映像檔與執行期的關鍵狀態如下：

- `agent/Dockerfile` 在 `INSTALL_CODEX=true` 時以 `CODEX_RELEASE`（單一來源於 `docker-bake.hcl`）、`CODEX_HOME=/opt/codex`、`CODEX_INSTALL_DIR=/usr/local/bin` 執行官方 `install.sh`，建立 `/opt/codex/packages/standalone/releases/${CODEX_RELEASE}-<arch>`、`/opt/codex/packages/standalone/current` 與 `/usr/local/bin/codex -> /opt/codex/packages/standalone/current/bin/codex`。tarball 展開後部分檔案保留上游 `1001:1001` 擁有權，且 `agent/Dockerfile` 目前將 `/opt` 設為 `0777`、未於建置期預產 `/opt/rtk`。
- 現有入口腳本在多個位置會以 root 權限對呼叫者可控路徑或持久化目錄子項執行跟隨 symlink 或跨掛載的操作：
  1. `agent/lib/common.sh` 的 `prepare_host_user` 會無條件建立並遞迴 `chmod 0777 /opt/codex`（第 419、471、491 行）；第 415–423 行（早期 `mkdir -p /opt/...`、`[ -d /opt/venv ] && chmod 0777 /opt/venv`）、第 430–439 行（`find /workspaces -maxdepth 2 -exec chown "$HOST_UID:$HOST_GID" {} +`，GNU `chown` 預設跟隨命令列 symlink）與第 445–529 行（對 `/opt/nvim-data/*`、`/opt/nvim-state/*`、`/opt/nvim-cache`、`/opt/opencode` 等執行 `chmod`/`chown`）均為路徑字串操作，會跟隨 symlink；並使用 `usermod -d "$HOST_HOME" -m`、`useradd -m` 與路徑字串操作 `$HOST_HOME` 子項（第 306–428 行）。
  2. `agent/lib/common.sh` 的 `prepare_herdr_core_state`（第 13–260 行）在 `root` 與 `host-user` 降權前以兩階段遞迴修改 `${XDG_STATE_HOME}/herdr-core` 之 ownership 與 mode，但目前未驗證 `mnt_id`，若其內部存在巢狀目錄或單檔 bind mount 仍可能改動外部掛載目標（而官方 `coding-agent` 與 `herdr-machine` 會將獨立 tmpfs／named volume 掛於 `herdr-core` 根本身）。
  3. `agent/lib/common.sh` 的 `common_init`（第 608–678 行）在 `root` 模式與降權後對 HOME 子路徑與指令檔直接執行 `mkdir -p`、`ln -sfn`、`[ -f ]`、`grep`、`>>`，且 `configure_git_identity`（第 671–678 行）直接呼叫 `git config --global`；`initialize_rtk`（第 689–742 行）目前於背景啟動 5 個 `rtk` 子行程，在 `root` 模式下直接執行 `rtk init -g --codex` 會跟隨 `AGENTS.md` symlink 追加內容。
  4. `agent/herdr-entrypoint.sh`（第 30–31 行）、`agent/herdr-remote-entrypoint.sh`（第 87–88 行）與 `agent/nvim-entrypoint.sh`（第 9–14 行，位於 `common_init` 之後）直接對三個 `XDG_*` 目錄執行 `mkdir -p` 與 `chmod 0777`。
- 實測本容器環境、Codex `0.174.0` 與 RTK `v1.3.0` 已確認八項事實：
  1. `features.daemon_updates` 僅能於 `/etc/codex/requirements.toml` 設定，設為 `false` 後 `codex features list` 回報 `daemon_updates = false`、`codex app-server daemon start` 不啟動 `pid-update-loop`，且 `codex app-server daemon update` 以非零退出並回報 managed policy 停用訊息。
  2. 未預先對齊 `current` 時，`codex app-server daemon start` 會複製 ~428 MB 至 `$CODEX_HOME/packages/app-server-daemon/releases/`；當 `current -> /opt/codex/packages/standalone/current` 已對齊時，直接執行 `/opt/codex/packages/standalone/releases/${CODEX_RELEASE}-<arch>/bin/codex`，不建立 `releases/`。
  3. 即使 `$CODEX_HOME/packages/app-server-daemon/` 內仍保留舊 `releases/`、`auto-update-version` 與 `selection-history`，只要 `daemon_updates = false` 且 `current` 指向映像檔套件，`daemon start/restart/version/stop` 與 `codex doctor` 在 root 與非 root（`/opt` 為 `1777`、`/opt/codex` 為 `root:root go-w`）下皆穩定執行映像檔版本。
  4. Codex `0.174.0`（`app-server-daemon/src/install_lock.rs`）與 `install.sh` 皆對 `$CODEX_HOME/packages/app-server-daemon/install.lock` 使用 `flock(2)`；實測 Python `fcntl.flock(fd, LOCK_EX)` 持有該鎖 2.5 秒時，`codex app-server daemon start`（全新未對齊目錄）阻塞至釋放鎖後才完成安裝啟動（3.89 秒，對照無鎖約 0.7 秒）。
  5. 實測本容器 Linux/Python 環境支援 `O_CREAT | O_EXCL` + `O_PATH | O_NOFOLLOW` + `fstat` + `/proc/self/fd/<fd>` 重新開啟正規檔（Linux `O_PATH` FD 本身對 `fchmod`/`fchown` 會回傳 `EBADF`，必須經 `/proc/self/fd/<pfd>` 重開可用 FD 後操作），以及 `libc.renameat2(dfd, tmp, dfd, name, RENAME_NOREPLACE)`（`RENAME_NOREPLACE = 1`：單一核心系統呼叫原子發布完整新檔、全程維持 `st_nlink == 1`、目標已存在時以 `EEXIST` 拒絕覆寫且絕不留下第二個硬連結）。
  6. 實測本容器 `/proc/self/fdinfo/<fd>` 暴露 `mnt_id:`（例如 `mnt_id: 989`），可在不依賴 `st_dev` 的前提下精準辨識包含同檔案系統 bind mount 與單檔 bind mount 在內的掛載邊界。
  7. 實測映像檔內 `rtk v1.3.0` 原生支援環境變數 `RTK_TELEMETRY_DISABLED=1`（`env override: RTK_TELEMETRY_DISABLED=1 (blocked)`），且 `rtk hook` 原生提供 `codex`、`claude`、`copilot`、`opencode` 子命令（`opencode` CLI 本身未提供無 LLM 之離線 plugin hook 觸發子命令）。
  8. 實測 `rtk telemetry disable` 與四個 `rtk init -g` 產出中僅 `config.toml` 的 `consent_date` 含當下時間戳（可於建置期正規化為固定值以達成位元組級可重現），其餘模板檔皆為固定靜態產物。

## Goals / Non-Goals

**Goals:**

- 讓 `docker-bake.hcl` 的 `CODEX_RELEASE` 成為容器內 Codex CLI 與對齊成功後新建／重啟之 `app-server-daemon` 的單一版本來源。
- 從系統策略層停用 daemon 自動更新與手動更新，不啟動 `pid-update-loop`，不向網路下載 daemon release。
- 在**所有容器入口與啟動模式**（`root`、`nvim-entrypoint`、`herdr-remote-entrypoint`、`host-user`、`prepare_host_user` 對 `/opt/*`、`/workspaces` 與 `$HOME` 的全部早期與後期 root 操作、`prepare_herdr_core_state`、`common_init` 含 `GIT_CONFIG_GLOBAL` 四態淨化與 `configure_git_identity_safe`、及無破壞性有界建置期模板 `initialize_rtk`）透過前置 `mnt_id` 邊界與 `O_NOFOLLOW`/`O_PATH`/`renameat2(RENAME_NOREPLACE)` 保護 `/opt/codex`、`/etc/codex/requirements.toml`、`/opt/rtk`、`/opt/coding-agent/instructions.md`、`/opt`（`root:root 1777`）、敏感 `$HOME` 子目錄與非受管／巢狀掛載，同時完整保留既有 shell/git/volumes/工作區/`hc server`/`.claude`/使用者自訂靜態檔與 JSON 設定，並維持 `coding-agent-launcher` 無 zombie 契約。
- 以無破壞性、全路徑逐元件 `O_NOFOLLOW | O_DIRECTORY`、嚴格擁有者／權限信任檢核與 Linux `O_CREAT | O_EXCL` + `O_PATH | O_NOFOLLOW` + `/proc/self/fd` 硬化 `install.lock`（`fchmod 0600` + `flock` + inode 穩定性檢核）原子對齊 `packages/app-server-daemon/current`，免除 ~428 MB 複製且不自動刪除既有 `releases/`。
- 在 `INSTALL_CODEX=false` 與 `INSTALL_RTK=false` 時不留各自對應之系統策略、設定、模板與 binary 產物。

**Non-Goals:**

- 不停用 `daemon_auto_start`，也不強迫為所有 `codex` 加上 `--no-daemon`。
- 不將執行期 `CODEX_HOME` 改指向 `/opt/codex`。
- 不提供容器內 `root` 自主操作之防竄改（防竄改契約涵蓋非 root 帳號與容器啟動階段全部 root 初始化不受持久化目錄／工作區／環境變數輸入誘導改寫系統路徑）。
- 不嘗試在容器內跨引擎猜測掛載來源；明確界定指定受管可寫掛載點（HOME 6 路徑 + `/opt` 3 路徑 + `${XDG_STATE_HOME}/herdr-core` + `/workspaces/<name>` 直接工作區）之信任邊界。
- 不保證**混合版本並行**（舊映像檔容器與其舊 `pid-update-loop` 同時共享 `codex_setting`）期間的 `current` 穩定性或版本一致性。
- 不於啟動時自動中止已運行中的舊 daemon 行程，也不自動刪除既有 volume 的舊 `releases/`。
- 不在離線容器 smoke test 內啟動真實 LLM API session 測試 OpenCode 互動式 plugin 執行期事件（離線測試涵蓋 `rtk hook opencode` 命令與 `opencode/rtk.ts` 語法・安裝路徑・可重現性）。

## Decisions

### 1. 受版控的系統層策略檔 `config/codex/requirements.toml` → `/etc/codex/requirements.toml`

- **作法**：於 repo 新增 `config/codex/requirements.toml`（`.dockerignore` 已包含 `!config/**`）：
  ```toml
  [features]
  daemon_updates = false
  ```
  在 `agent/Dockerfile` 中建立 `/etc/codex`（`root:root 0755`）並以 `COPY --chmod=0644 config/codex/requirements.toml /etc/codex/requirements.toml` 安裝；當 `INSTALL_CODEX != "true"` 時於清理層執行 `rm -rf /etc/codex`。

### 2. 建置期可重現預產 `/opt/rtk` 設定與靜態模板 + `RTK_TELEMETRY_DISABLED=1`（`INSTALL_RTK=true`）

- **作法**：在 `agent/Dockerfile`：
  1. 於 `INSTALL_RTK = "true"` 區塊（遵循 `SHELL ["/bin/bash", "-euo", "pipefail", "-c"]`，絕不吞錯）建立 `/tmp/rtk-bake/{home,data,state,cache,tmp,work}` 與 `/opt/rtk/templates/{codex,copilot/hooks,opencode,claude}`，以顯式固定環境與受控 `cwd` 依序執行 5 條命令（任一失敗即中止建置），將 `/opt/rtk/config.toml` 之動態 `consent_date` 正規化為固定值 `"1970-01-01T00:00:00Z"`，完成 9 檔映射與嚴格建置期校驗（非空、JSON/TOML 合法、`telemetry.enabled is False`、無 `/tmp/rtk-bake` 洩漏、無 `/opt/nvim-data/rtk` 殘留），設為 `root:root`（目錄 `0755`、檔案 `0644`）並移除 `/tmp/rtk-bake`。
  2. 設定 `ENV RTK_TELEMETRY_DISABLED="1"`。**明確邊界**：僅設定 `RTK_TELEMETRY_DISABLED=0` 只解除環境變數強制停用，實際狀態仍受對應 `rtk/config.toml` 控制（預設唯讀 `/opt/rtk/config.toml` 下仍停用）；使用者若需自訂啟用 telemetry，須同時設定 `RTK_TELEMETRY_DISABLED=0` 並提供可寫之自訂 `XDG_CONFIG_HOME`（含自身 `rtk/config.toml`）。
  3. 當 `INSTALL_RTK != "true"` 時不建立 `/opt/rtk`。

### 3. 全入口受保護路徑防禦（`/opt/*`、`herdr-core` 與 `/workspaces` 目錄 FD + `mnt_id` 化、`HOST_HOME` 白名單、全分支 UID/GID/mode 保留原子替換、父 shell `GIT_CONFIG_GLOBAL` 四態淨化與無破壞性靜態模板保留）

- **作法**：
  1. **映像檔層（`agent/Dockerfile`）**：`/opt/codex` 設為 `chown -R root:root /opt/codex && chmod -R u=rwX,go=rX /opt/codex`；`/opt` 設為 `chmod 1777 /opt`。
  2. **`fix_opt_writable_tree_safe`（全面取代 `prepare_host_user` 第 415–423 行早期與第 445–529 行後期所有 `/opt/*` 路徑字串操作，並移除 `initialize_rtk` 死碼 `chmod -R 0777`）**：
     - **嚴格前置驗證 `/opt` `opt_mnt_id`（於任何 `fchmod` 或 `mkdir` 之前）**：以 `O_RDONLY | O_NOFOLLOW | O_DIRECTORY` 開啟 `/opt`（`opt_fd`）、驗證 `root:root` 並**立即讀取 `/proc/self/fdinfo/<opt_fd>` 取得 `opt_mnt_id`**；若 `fdinfo` 不可用或缺少 `mnt_id:`，立即印警告返回（**零 `fchmod`、零 `mkdir`、`/opt` owner/mode/ctime 不變且不建立缺失根**）。
     - **明確區分 `/opt` 掛載白名單根 vs 本地受管根**：3 個官方掛載點（`/opt/nvim-data`、`/opt/nvim-state`［排除 `herdr-core`］、`/opt/nvim-cache`）允許獨立掛載並各鎖定單一 `root_mnt_id`（拒絕巢狀子掛載）；其餘 `/opt` 本地受管根（必要：`opencode`、`gh`、`glab-cli`；選用僅已存在時處理：`nvim`、`venv`）**必須滿足 `mnt_id == opt_mnt_id`**（遇獨立掛載印警告跳過）；**明確排除 `/opt/codex`、`/opt/rtk`、`/opt/coding-agent` 與 `/opt/nvim-state/herdr-core`**。
     - **正規檔安全重開可用 FD**：先以 `pfd = os.open(name, O_PATH | O_NOFOLLOW, dir_fd=dfd)` + `st = os.fstat(pfd)` 驗證 `S_ISREG`、`st_nlink == 1` 且 `mnt_id(pfd) == root_mnt_id`，再透過 `rfd = os.open(f"/proc/self/fd/{pfd}", os.O_RDONLY | os.O_NONBLOCK)` 重開並重驗 `(st.st_dev, st.st_ino)`、`rst.st_nlink == 1` 與 `mnt_id(rfd) == root_mnt_id` 後才呼叫 `os.fchown`/`os.fchmod`（`/proc/self/fd` 不可用或重開失敗時印警告跳過不中止）。
     - **相容 `/opt/nvim-data/rtk/history.db` 與 SQLite sidecar（`-wal`/`-shm`）**：`host-user` 模式下保留合法單連結正規檔內容並透過重開 `rfd` 修正原 `root` 擁有權使 `$HOST_USER` 可正常讀寫；對 symlink、硬連結或巢狀子掛載哨兵零改動；`root` 模式下完全不變。
  3. **強化 `prepare_herdr_core_state`（`agent/lib/common.sh` 第 13–260 行）之 `mnt_id` 前置防護與缺失目錄安全建立**：
     - 將 `${XDG_STATE_HOME}/herdr-core` 根本身明確納入官方受管狀態根信任邊界（允許如 `coding-agent` 之 tmpfs 或 `herdr-machine` 之獨立 state volume 掛於 `herdr-core` 根本身）。
     - **於任何 `os.makedirs`、`os.mkdir` 或 Phase 1 鎖定／`fchown`/`fchmod` 之前**：
       1. 自 `/` 逐元件以 `O_RDONLY | O_NOFOLLOW | O_DIRECTORY` 走訪 `base_dir`（已由 `sanitize_xdg_env` 限制為 `/opt/nvim-state` 或 `$HOME/.local/state`），並**逐層記錄與比對每一個已存在元件之 `mnt_id`**（支援測試注入 `fdinfo` 路徑；任一層無法取得 `fdinfo`/`mnt_id:` 立即中止回錯且絕不建立缺失目錄、父目錄 metadata 零改動）：
          - 當 `base_dir == "/opt/nvim-state"`：允許 `/opt/nvim-state` 本身為官方獨立掛載（記錄 `base_mnt_id`）。
          - 當 `base_dir == "$HOME/.local/state"`：允許 `$HOME/.local` 本身為官方獨立掛載（記錄 `local_mnt_id`），**但已存在之 `state` 子目錄必須滿足 `mnt_id(state_fd) == local_mnt_id`**（嚴格拒絕 `$HOME/.local/state` 為指向外部目錄之巢狀 bind mount，零改動中止）。
          - `ensure_safe_xdg_dir` 依目標套用一致之逐層 `mnt_id` 白名單：`/opt/nvim-cache`、`/opt/nvim-data`、`/opt/nvim-state` 各自可為官方獨立掛載根（且 `/opt` 須為 `root:root`），`$HOME/.cache` 須滿足 `mnt_id == home_mnt_id`，`$HOME/.local` 可為官方獨立掛載根（`local_mnt_id`）而 `$HOME/.local/share` 與 `$HOME/.local/state` 須滿足 `mnt_id == local_mnt_id`（其下非授權子掛載皆拒絕）。
       2. 通過前置 `fdinfo` 與祖先掛載邊界驗證後，才由已驗證父目錄 FD 以 `O_NOFOLLOW` 原子建立並開啟缺失之 `base_dir` 與 `herdr-core`（新建之 `state` 須滿足 `mnt_id == local_mnt_id`、新建之 `herdr-core` 須滿足 `mnt_id == base_mnt_id`，已存在之 `herdr-core` 允許為官方獨立掛載並記錄 `hc_mnt_id`；若建立後檢核失敗且尚未寫入內容則 `os.rmdir` 回滾空目錄）。
       3. 對開啟之 `hc_fd` 執行唯讀預檢遍歷其內所有子目錄與非 symlink 項目（目錄以 `O_NOFOLLOW | O_DIRECTORY`、非目錄以 `O_PATH | O_NOFOLLOW`），確認皆滿足 `mnt_id(fd) == hc_mnt_id`；若偵測到任何巢狀目錄或單檔 bind mount，於任何 Phase 1 鎖定或權限變更前立即報錯中止（零修改，並由外層依 `CODING_AGENT_HC_STATE_STRICT` 處理），並於 Phase 1／Phase 2 與 rollback 再次核對 `mnt_id == hc_mnt_id`。
  4. **`fix_workspaces_ownership_safe`（全面取代 `prepare_host_user` 第 430–439 行之 `find /workspaces -maxdepth 2 -exec chown`）**：
     - 開啟 `/workspaces`（`ws_fd`，`O_RDONLY | O_NOFOLLOW | O_DIRECTORY`）並前置讀取 `ws_mnt_id`（`fdinfo` 不可用即印警告返回零寫入）；僅於 `st_uid == 0` 時 `os.fchown(ws_fd, HOST_UID, HOST_GID)`。
     - 對 `/workspaces` 之直接子項（depth 1，如 `/workspaces/<name>`）：跳過 symlink、硬連結與特殊檔；單連結正規檔驗證 `mnt_id == ws_mnt_id` 且 `st_uid == 0` 後經重開可用 FD 再 `os.fchown`；對實體目錄以 `O_RDONLY | O_NOFOLLOW | O_DIRECTORY` 開啟（`child_fd`）並取得其 `child_mnt_id`（允許 depth 1 工作區為獨立掛載點），僅於 `st_uid == 0` 時 `os.fchown(child_fd, HOST_UID, HOST_GID)`。
     - 針對 `child_fd` 內直接子項（depth 2）：跳過 symlink、硬連結（`st_nlink > 1`）與特殊檔，子目錄嚴格驗證 `mnt_id == child_mnt_id`（拒絕跨入巢狀子掛載），單連結正規檔驗證 `mnt_id == child_mnt_id` 且 `st_uid == 0` 後經 `/proc/self/fd/<pfd>` 重開可用 FD 再 `os.fchown`（遇 `EROFS`/`EPERM` 或 `/proc/self/fd` 失敗印警告跳過）。
  5. **`HOST_HOME` 正向白名單、移除 `usermod -m`/`useradd -m` 與缺失 `/home/<name>` 安全建立（`prepare_host_user`）**：驗證 `HOST_HOME` 須為正規化絕對路徑、非 `/` 且嚴格為 `/home/<name>`（`[A-Za-z0-9._-]+`）；驗證 `/home`（`home_root_fd`）為 `root:root` 且 `(st_mode & 0o022) == 0` 並取得 `home_root_mnt_id`；違規即 fail closed；移除全部 `usermod -m` 與 `useradd -m`；缺失 `/home/<name>` 時於 `home_root_fd` 內原子 `os.mkdir(name, 0o755)` 後開啟 `home_fd` 驗證 `mnt_id == home_root_mnt_id`（失敗回滾空目錄並返回 1）。
  6. **共用安全讀寫基礎原語（所有 HOME、指令檔、Git config 與 RTK 模板操作共用）**：
     - **`read_bounded_fd(fd, max_bytes=1048576)`**：先驗 `st_size <= max_bytes` 並以迴圈實際最多讀取 `max_bytes + 1` bytes（超限立即降級不改目標），涵蓋增長中檔案、`st_size` 不符實際位元組之檔案系統、既有使用者檔與靜態模板檔。
     - **`publish_new_file_noreplace(dir_fd, name, data, mode)`**：於 `dir_fd` 建立唯一暫存檔（`O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW`），寫完、`os.fsync` 關閉後以 Linux `libc.renameat2(dir_fd, tmp, dir_fd, name, RENAME_NOREPLACE)` 單一系統呼叫原子發布（全程 `st_nlink == 1`、`EEXIST` 絕不覆寫、不支援時印警告清理暫存並降級）。
     - **`replace_existing_file_atomic(dir_fd, name, data, orig_uid, orig_gid, orig_mode)`（root 與非 root 全分支皆驗證保留原 POSIX `(uid, gid, mode)`）**：非 root 遇 `orig_uid != os.geteuid()` 立即警告保留異主原檔不動；於同目錄暫存檔寫入後，root 呼叫 `os.fchown(tfd, orig_uid, orig_gid)`、非 root 且 `tst.st_gid != orig_gid` 時呼叫 `os.fchown(tfd, -1, orig_gid)`；呼叫 `os.fchmod(tfd, orig_mode)` 後於**全分支重驗 `nst.st_uid == orig_uid`、`nst.st_gid == orig_gid` 與 `mode == orig_mode`**，無法保留時刪除暫存、印警告並保留原檔不動，通過後 `os.fsync` + `os.replace`。僅保留標準 POSIX `(uid, gid, mode)`，不保留 ACL/xattr。
  7. **統一掛載邊界不變量與 `fdinfo` 前置防護**：於任何寫入前確認 `mnt_id` 可用；本地 HOME 項目鎖定 `home_mnt_id`；指定受管獨立掛載根（HOME 6 路徑 + `/opt/nvim-{data,state,cache}` 3 路徑 + `${XDG_STATE_HOME}/herdr-core` + `/workspaces/<name>` 直接工作區）各自鎖定單一 `root_mnt_id`；`.ssh`、非白名單掛載與所有巢狀／單檔子掛載均零改動。
  8. **`prepare_host_home_safe`（取代 `prepare_host_user` 第 366–428 行）**與 **`init_home_agent_links_safe`（取代 `common_init` 第 608–664 行）**：區分純連結槽位（`.claude`/`.claude.json`/`skills`/`.config/opencode/AGENTS.md`/`/opt/opencode/AGENTS.md`）與可追加正規指令檔（`.codex/AGENTS.md`/`claude_dir_fd/CLAUDE.md`）。
  9. **父 shell `GIT_CONFIG_GLOBAL` 四態淨化、保留 Git 原生 XDG 行為與 `configure_git_identity_safe`（取代 `agent/lib/common.sh` 第 671–678 行）**：
     - 在 `common_init` 中**不論是否提供 `GIT_USER_NAME`/`GIT_USER_EMAIL`**，以 `[ "${GIT_CONFIG_GLOBAL+x}" = "x" ]` 處理四態：(1) 未設定 → 無警告略過；(2) 精確字面等於 `"$_home/.gitconfig"`（不正規化放行含中間 symlink 之路徑）→ 無警告保留；(3) 已設定為空字串 `""` → 印警告並 `unset GIT_CONFIG_GLOBAL`（避免 Git 回傳退出碼 128）；(4) 任何其他路徑或含中間 symlink 路徑 → 印警告並 `unset GIT_CONFIG_GLOBAL`。
     - **明確區分未設定 vs 顯式 `GIT_CONFIG_GLOBAL="$HOME/.gitconfig"` 之 Git 原生語義**：
       - 當提供 `GIT_USER_NAME`/`GIT_USER_EMAIL` 時，`configure_git_identity_safe` 專一寫入經驗證之 `home_fd/.gitconfig`（絕不寫入 `$XDG_CONFIG_HOME/git/config` 或外部路徑）；一旦 `$HOME/.gitconfig` 存在，Git 後續 `git config --global` 寫入目標為 `$HOME/.gitconfig` 且讀取優先序高於 `$XDG_CONFIG_HOME/git/config`。
       - 當未提供 identity 且 `$HOME/.gitconfig` 不存在時：若最終 `GIT_CONFIG_GLOBAL` 為**未設定**（狀態 1、3、4），保留 Git 原生讀取／寫入既有 `$XDG_CONFIG_HOME/git/config` 之標準行為；若呼叫者顯式設定並保留了 **`GIT_CONFIG_GLOBAL="$_home/.gitconfig"`**（狀態 2），則維持 Git 顯式覆寫語義——僅以 `$_home/.gitconfig` 作為唯一 global 設定來源，不回退 `$XDG_CONFIG_HOME/git/config`（該檔不存在時，依 Git 原生子命令語義 `git config --global --list` 回傳退出碼 128、`git config --global --get <key>` 回傳退出碼 1 且輸出為空，寫入 `git config --global <k> <v>` 則新建 `$_home/.gitconfig`）。
     - `configure_git_identity_safe` 透過 `home_fd` + `home_mnt_id` + `O_PATH | O_NOFOLLOW` + `st_nlink == 1` + `read_bounded_fd` 驗證既有 `.gitconfig`，於私密 `0700` 暫存檔以 `env -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_SYSTEM git config --file` 格式化後以 `publish_new_file_noreplace` 或 `replace_existing_file_atomic` 安全寫回。
  10. **無破壞性有界同步建置期模板合併 `sync_rtk_templates_safe`（取代 `initialize_rtk` 背景 supervisor，同步更新 `coding-agent-launcher` 規格）**：
      - `INSTALL_RTK=false` 立即無警告返回 0；啟用時每檔透過 `read_bounded_fd`（最多 `1 MiB + 1 byte`）搭配可中斷操作 `5.0 秒` 單調時鐘 + `signal.alarm(5)` 預算（核心態不可中斷 D-state I/O 屬 OS 層限制）；缺失新檔採 `publish_new_file_noreplace`；既有靜態目標檔（`codex/RTK.md`、`claude/RTK.md`、`copilot/copilot-instructions.md`、`opencode/plugins/rtk.ts`）同內容靜默略過、異內容印警告完整保留不覆蓋；既有指令檔（`AGENTS.md`/`CLAUDE.md`）採 `read_bounded_fd` + `replace_existing_file_atomic`（舊版 `/opt/coding-agent/instructions.md` symlink 靜默跳過）；全程不寫入 `/opt/rtk` 或 `/opt/nvim-data/rtk/history.db`。
      - **三個 agent 全陣列與巢狀欄位精確 JSON schema、等價判定與結構化合併規則**（缺失時皆以 `publish_new_file_noreplace` 發布；既有檔皆先驗單連結正規檔、`mnt_id`、`read_bounded_fd` 與 `json.loads` 合法性，保留所有未知合法鍵值；任何違規即印警告並保持原檔 100% 不動）：
        1. **Codex（`.codex/hooks.json`）與 Claude（`claude_dir_fd/settings.json`）**：
           - 頂層須為 `dict`；可選鍵 `"hooks"` 若存在須為 `dict`；可選鍵 `"hooks.PreToolUse"` 若存在須為 `list`。
           - **全陣列嚴格校驗**：`hooks.PreToolUse` 內**每一個元素**皆須為 `dict`；可選鍵 `"matcher"` 若存在須為 `str`；可選鍵 `"hooks"` 若存在須為 `list`，且其內**每一個子項**皆須為 `dict`、必含 `str` 型別 `"type"`，當 `type == "command"` 時必含 `str` 型別 `"command"`；子項可選 `"args"`（`list[str]`）、`"if"`（`str`）、`"timeout"`（有限正數非 `bool`）、`"async"`（`bool`）、`"env"`（`dict[str, str]`）、`"cwd"`（`str`）若存在須型別正確（任一元素或子項型別不符，整份檔案視為非預期結構，印警告並保留原檔不動；非 RTK 項目與其他事件之未知合法鍵值皆原樣保留）。
           - **全域 matcher 掃描、精確命令辨識與封閉鍵白名單（Closed-World）可判定等價性**：**先掃描 `hooks.PreToolUse` 內每一個 matcher 群組 `m`**（涵蓋 `matcher == "Bash"`、省略 `matcher`、`matcher == "*"`、`matcher == "Bash|PowerShell"` 及任何其他 matcher 字串，絕不誤判 `PostToolUse` 或其他事件），對每筆 `type == "command"` 子項 `h` 分類如下：
             - **直接執行形式**（具 `"args"` 鍵，依 Claude Hooks 參考文件 `command` 直接執行無 shell 解析）：精確命中為 `h["command"] in ("rtk", "/usr/local/bin/rtk")`（**絕不 `.strip()`**）且 `h["args"] == ["hook", agent]`；可疑／無法判定之 RTK 變體包含：`h["command"]` 含前後空白但 `.strip()` 為 `"rtk"`/`"/usr/local/bin/rtk"` 且 `args == ["hook", agent]`、`h["command"].strip() == f"rtk hook {agent}"`（如 `{"type": "command", "command": "rtk hook claude", "args": []}`），或包裝／靜態 RTK token 命中（如 `exec`/`command` 透過 `env`/`sh` 等包裝且 `args` 或字串含獨立 `rtk` 與 `hook` token）。
             - **Shell 形式**（無 `"args"` 鍵）：精確命中為 `h["command"].strip() in (f"rtk hook {agent}", f"/usr/local/bin/rtk hook {agent}")`；包裝／可疑 RTK 命中為不符合精確字面但靜態掃描含獨立 `rtk` token 與 `hook` token（例如 `env rtk hook claude`、`sh -c "rtk hook codex"`），一律歸入優先序 2 警告保留。
             - **確定等價於受管同步阻塞模板**，若且唯若同時滿足：(a) 外層 matcher 物件鍵集合精確為 `{"matcher", "hooks"}` 且 `m["matcher"] == "Bash"`（無額外 matcher 層條件鍵、非通配／複合／省略 matcher）；(b) 子項鍵集合為**封閉允許子集**——Shell 形式限 `<= {"type", "command", "timeout", "async", "env", "cwd"}`（Codex/Claude 皆適用），Claude 直接執行形式限 `<= {"type", "command", "args", "timeout", "async", "env", "cwd"}`（**凡含 `"if"`、`"once"`、`"shell"` 或任何未識別額外鍵者一律不可判為確定等價**；Codex 若對 RTK 項帶 `"args"` 亦因無法確定 Codex 支援直接執行而歸入優先序 2）；(c) 執行參數靜態安全：`h.get("async") is not True`、`h.get("timeout") is None or h["timeout"] >= 5`、`h.get("env") in (None, {})` 且 `h.get("cwd") in (None, ".")`。
           - **三段處理優先序與合併（先計數 `equiv_count` 與 `other_rtk_count`）**：掃描全部 `hooks.PreToolUse` matcher 群組，統計精確 `Bash` matcher 內符合確定等價條件之項目數 `equiv_count`，以及任何其他 RTK 命中／包裝／可疑項數 `other_rtk_count`（涵蓋省略 matcher、`*`、`Bash|PowerShell`、非精確 matcher、具 matcher 層額外鍵，或同一精確 `Bash` 內含 `"if"`、`{"command": "rtk hook claude", "args": []}`、包裝命令如 `env rtk hook claude`、`async: true`、`timeout < 5`、自訂 `"env"`、非 `"."` `"cwd"` 或任何未識別額外鍵之 RTK 項）：
             1. **靜默 no-op**：若且唯若 `equiv_count == 1` 且 `other_rtk_count == 0`（無任何並存之包裝／自訂／跨 matcher／重複 RTK 項）。
             2. **印警告並保留原檔不動（不刪不改使用者 hook、不重複安裝）**：若 `other_rtk_count > 0`（即使同一 `Bash` matcher 另含確定等價項亦須警告）或 `equiv_count > 1`（既有重複等價項）。
             3. **合併追加受管模板**：若 `equiv_count == 0` 且 `other_rtk_count == 0`（全部皆為合法非 RTK 項），若已有鍵集合精確為 `{"matcher", "hooks"}` 且 `matcher == "Bash"` 之項目，於其 `hooks` 尾端追加 `{ "type": "command", "command": expected_cmd }`，否則於 `hooks.PreToolUse` 追加全新受管 matcher 物件（缺失 `"hooks"` 或 `"PreToolUse"` 時補建），保留全部其他鍵值、事件與自訂 hooks，以 `replace_existing_file_atomic` 更新。
        2. **Copilot（`$_home/.copilot/hooks/rtk-rewrite.json`）**：
           - **`COPILOT_HOME` 偵測與範圍**：本函式僅管理預設使用者路徑 `$_home/.copilot`。若環境變數 `COPILOT_HOME` 已設定且非空、且字面不等於 `"$_home/.copilot"`，直接**印出警告並跳過 Copilot 模板同步**（不寫入 `$_home/.copilot`，亦不寫入未驗證之外部 `$COPILOT_HOME`）。
           - **單檔結構 Schema**：頂層須為 `dict`；可選鍵 `"version"` 若存在必須為整數 `1`（嚴格檢查 `type(v) is int and v == 1`，拒絕 `True`/`False` 布林值及其他版本號）；可選鍵 `"hooks"` 若存在須為 `dict`；**同時驗證可選鍵 `"hooks.PreToolUse"`（VS Code 相容 PascalCase）與 `"hooks.preToolUse"`（GitHub Copilot 原生 camelCase）**：兩者凡存在皆須為 `list`，且兩陣列內**每一個元素**皆須為 `dict`：可選 `"type"` 省略時預設為 `"command"`（存在時須為 `str`）；當有效型別為 `"command"` 時，須為兩種互斥形式之一：(i) `exec` 形式——具 `"exec"`（`str`，不可為 `list`）、可選 `"args"`（`list` of `str`），且**嚴格禁止**同時出現 `"command"`、`"bash"` 或 `"powershell"`；或 (ii) shell 命令形式——至少具 `"command"`（`str`）、`"bash"`（`str`）或 `"powershell"`（`str`）之一（不具 `"exec"` 或 `"args"`），且所有出現鍵型別正確；可選 `"cwd"` 若存在須為 `str`；可選 `"env"` 若存在須為 `dict`（鍵與值皆為 `str`）；可選 `"timeout"` 與 `"timeoutSec"` 若存在須為有限正數（`isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) and v > 0`）。任一事件陣列有違規即印警告並保留原檔不動。
           - **Linux 有效命令選擇、精確等價 vs 可疑／包裝 RTK 偵測分離**：
             - **Linux 有效 shell 命令選擇函式 `linux_shell_cmd(entry)`**：若 `"bash"` 在 `entry` 內取 `entry["bash"]`；否則若 `"command"` 在 `entry` 內取 `entry["command"]`；否則（例如合法跨平台僅含 `"powershell"` 之項目，如 `{"type": "command", "powershell": "Write-Output hello"}`）回傳 `None`（**Linux 無適用命令**，絕不觸發缺鍵例外，於同檔與跨檔預檢皆視為合法非 Linux 項目並完整保留原樣）。
             - **精確 RTK 命令命中（用於判定確定等價）**：`exec` 形式精確比對 `entry["exec"] in ("rtk", "/usr/local/bin/rtk")`（**絕不 `.strip()`**）且 `entry.get("args") == ["hook", "copilot"]`；shell 形式於 `cmd = linux_shell_cmd(entry)` 非 `None` 時比對 `cmd.strip() in ("rtk hook copilot", "/usr/local/bin/rtk hook copilot")`。
             - **可疑／包裝 RTK 偵測（用於防重複保守降級，歸類 `has_rtk`／優先序 2）**：包含前後空白 `exec: " rtk "`、`exec: "rtk hook copilot"`，以及任何不滿足精確字面但靜態掃描（對 `cmd = linux_shell_cmd(entry)` 非 `None` 時，或 `exec`+`args` 串接）含獨立 `rtk` token 與 `hook` token 之包裝命令（例如 `env rtk hook copilot`、`sh -c "rtk hook copilot"`、或 `exec: "env"` + `args: ["rtk", "hook", "copilot"]`）。
             - 依 GitHub Copilot 優先序計算有效逾時 `effective_timeout`：若具 `"timeoutSec"` 取其值，否則若具 `"timeout"` 取其值，否則為 `None`。
             - 一筆位於 `hooks.PreToolUse` 且精確匹配之 RTK 項目判定為**確定等價於受管模板**，若且唯若：鍵集合為**封閉允許子集**（shell 形式 `<= {"type", "command", "bash", "powershell", "cwd", "env", "timeout", "timeoutSec"}`、`exec` 形式 `<= {"type", "exec", "args", "cwd", "env", "timeout", "timeoutSec"}`，**任何未識別額外鍵皆不可判為確定等價**），且無自訂 `"env"`（省略或 `{}`）、`"cwd"` 省略或為 `"."`、`effective_timeout is None or effective_timeout >= 5`。
           - **唯讀優先之三態有界預檢順序與缺失目錄安全建立（確保非 `clean` 時 100% 零修改）**：
             - **階段 A（純唯讀預檢，絕不建立任何缺失目錄）**：自已驗證之 `home_fd`（`home_mnt_id`）出發：
               1. 嘗試以 `O_RDONLY | O_NOFOLLOW | O_DIRECTORY` 開啟 `.copilot`：若 `FileNotFoundError`（如全新空 HOME），安全確認 `settings.json` 與 `hooks/` 皆不存在 → 預檢直接為 **`clean`**（此時不建立任何目錄）；若非目錄／symlink／異 `mnt_id`／不可開啟 → 預檢為 **`undeterminable`**。
               2. 若 `copilot_dir_fd` 存在：先以 `O_PATH | O_NOFOLLOW` 檢查 `settings.json`（缺失視為空集合；存在則驗單連結正規檔、同 `mnt_id`、`read_bounded_fd` 與頂層 `hooks` schema／RTK 掃描）；再嘗試以 `O_RDONLY | O_NOFOLLOW | O_DIRECTORY` 開啟 `hooks`（若 `FileNotFoundError` 則**不建立 `hooks/`**，安全視為空集合；若非目錄／symlink／異 `mnt_id`／不可開啟則為 `undeterminable`；若存在則列舉除 `rtk-rewrite.json` 外全部 `*.json`，最多 64 檔、每檔 `O_PATH | O_NOFOLLOW` + 同 `mnt_id` + `read_bounded_fd`，共享 `5.0 秒` 預算）。
               3. 綜合產出唯一三態（先以兩個獨立布林 `saw_undeterminable` 與 `saw_rtk` 完整掃描 `settings.json` 與上限內所有同目錄他檔，再以**與列舉順序無關之固定優先序 `undeterminable` > `has_rtk` > `clean`** 映射）：
                  - **`undeterminable`**（`saw_undeterminable == True`，優先序最高）：超過 64 檔、目錄／檔案類型異常、symlink／硬連結／異 `mnt_id`、超 `1 MiB`、不可讀、非法 JSON／schema 或逾時而無法可靠排除 RTK（即使同時於他檔觀察到 RTK，回傳狀態仍固定為 `undeterminable` 且可於警告附帶已觀察原因）。
                  - **`has_rtk`**（`saw_undeterminable == False and saw_rtk == True`）：全部受檢檔皆合法可讀，且至少一個同目錄他檔或 `settings.json` 內嵌 `hooks` 含精確或可疑／包裝 RTK 項。
                  - **`clean`**（`saw_undeterminable == False and saw_rtk == False`）：全部受檢檔皆合法且不含任何 RTK／包裝項。
             - **階段 B（統一決策與延遲建目錄，保證與 Spec/Tasks 100% 一致）**：
               - **若預檢為 `has_rtk` 或 `undeterminable`**：**立即印出明確警告並零修改返回**（無論 `rtk-rewrite.json` 缺失、已達確定等價或未等價；若 `.copilot` 或 `.copilot/hooks` 原不存在，**絕不建立且父目錄 owner/mode/mtime/ctime 完全不變**）。
               - **若預檢為 `clean`**：
                 - 若 `copilot_hooks_fd` 已存在且 `rtk-rewrite.json` 存在，統計其 `equiv_count`（`hooks.PreToolUse` 中確定等價項數）與 `other_rtk_count`（`hooks.PreToolUse` 中非等價／包裝／可疑 RTK 項，以及 `hooks.preToolUse` 中任何 RTK／可疑項）：(1) 若 `equiv_count == 1` 且 `other_rtk_count == 0` → **靜默 no-op**；(2) 若目標 schema 無效、`other_rtk_count > 0`（即使與確定等價項並存於同一 `PreToolUse` 亦須警告）、`equiv_count > 1` 或檔案僅具 `hooks.preToolUse` 而缺 `hooks.PreToolUse` → **印警告並零修改保留原檔**；(3) 否則（`equiv_count == 0` 且 `other_rtk_count == 0`）保留全部合法非 RTK 項（含僅 `powershell` 項與未知合法欄位）並追加受管模板至 `hooks.PreToolUse`（`{ "type": "command", "command": "rtk hook copilot", "cwd": ".", "timeout": 5 }`；缺 `"version"` 時補 `1`）以 `replace_existing_file_atomic` 更新。
                 - 若需發布缺失之 `rtk-rewrite.json`：僅於此時才自 `home_fd`／`copilot_dir_fd` 安全以 `os.mkdir(..., 0o755, dir_fd=...)` 建立缺失之 `.copilot` 與 `hooks`（容忍並行 `FileExistsError`），隨即以 `O_RDONLY | O_NOFOLLOW | O_DIRECTORY` 重開並驗證 `mnt_id == home_mnt_id` 與所有權（若遇 `FileExistsError` 代表並發已建立，重跑同目錄他檔預檢確認仍為 `clean` 才發布），最後以 `publish_new_file_noreplace` 發布模板（第二次啟動命中 (1) 冪等靜默 no-op）。
           - **並發、動態腳本、跨來源與離線驗證邊界**：
             - **跨檔並發邊界**：`RENAME_NOREPLACE` 僅保護單一目標檔名 `rtk-rewrite.json`，無法使多檔預檢（`hooks/*.json` + `settings.json`）與發布成為 POSIX 原子交易；因此跨檔去重保證**僅在預檢至發布期間無非協作外部寫入者同時新增／改寫他檔之前提下成立**（若發生該競態，單檔發布仍維持 `st_nlink == 1` 不損毀檔案，且下次啟動預檢即會偵測並發出跨檔重複警告）。
             - **靜態偵測與外部來源邊界**：任意不透明 shell 腳本、環境變數或自訂包裝程式若動態呼叫 `rtk` 而無靜態 `rtk`+`hook` token，無法以靜態分析完全判定；此外，非預設 `COPILOT_HOME`（警告跳過）、repository 層（`.github/hooks/*.json`、repo `.claude`/`.codex`）、plugin 層與 enterprise／organization policy 層等外部來源亦超出本函式去重範圍，應由使用者／管理員避免跨層重複配置。
             - **離線 vs 真實互動 runtime 邊界**：映像檔內建離線 smoke test 實測 `rtk hook codex`/`claude`/`copilot`/`opencode` 二進位（其中 `rtk hook copilot` 實測 PascalCase 與 camelCase payload 之 **`rtk` 二進位解析與改寫能力**，不推定 Copilot CLI 宿主之實際載入／觸發行為），並驗證上述三 agent 全部單檔、三態跨檔預檢、`COPILOT_HOME`、inline `settings.json` 與並發邊界屏障 fixture；實際 Copilot CLI / Claude 宿主 runtime 之事件觸發次數、來源合併與格式相容性須於支援版本且已認證之互動 runtime 環境另行驗證。
  11. **統一 XDG 時序（含 `agent/nvim-entrypoint.sh` 移至 `common_init` 之前）、`sanitize_xdg_env`、`ensure_safe_xdg_dir` 與 `verify_codex_protected_paths` fail-closed 守衛**（含條件化檢查啟用 RTK 時之 `/opt/rtk` `root:root 0755`）。

### 4. 無破壞性對齊：保留既有 `releases/`、僅原子對齊 `current -> /opt/codex/packages/standalone/current`

- **作法**：`common_init` **絕不自動刪除** `$CODEX_HOME/packages/app-server-daemon/` 內的 `releases/`、`auto-update-version` 或 `selection-history`，僅將 `packages/app-server-daemon/current` 指向 `/opt/codex/packages/standalone/current`。

### 5. 全路徑信任檢核 + Linux `O_PATH` 無副作用硬化 `install.lock` 之 `align_codex_daemon_package`

- **Linux `/proc/self/fd` 三狀態契約**：(1) 符合信任規則且已對齊 → Fast Path 靜默返回 0；(2) 未對齊且無 `install.lock` → `O_CREAT | O_EXCL` 新建並完成對齊（不依賴 `/proc/self/fd`）；(3) 未對齊且既有 `install.lock` 存在 → `O_PATH | O_NOFOLLOW` 驗證單連結同主正規檔後透過 `/proc/self/fd/<path_fd>` 重開（若 `/proc/self/fd` 不可用或重開失敗則印警告降級返回 0）。
- **流程**：於 `common_init` 內（降權完成與 `init_home_agent_links_safe` 之後）以非致命方式呼叫，驗證全路徑祖先與三層目錄 `st_uid == euid` 與 `(st_mode & 0o022) == 0`，以 2.0 秒逾時取得 `install.lock`（`fchmod 0600` + `flock` + inode 穩定性檢核），鎖內二次檢查並原子對齊 `current`。
- **明確的並發與失敗邊界**：`current` 替換與既有設定檔更新受 POSIX `rename(2)` 限制，無法防止非協作外部進程於檢查後、替換前同時改寫同一檔案；同理，Copilot 多檔預檢（`hooks/*.json` + `settings.json`）與後續發布 `rtk-rewrite.json` 非跨檔交易，其跨檔去重保證僅在預檢至發布期間無非協作外部寫入者之前提下成立；新檔一律採 `renameat2(RENAME_NOREPLACE)`，全程維持 `st_nlink == 1`。

### 6. 容器內 `smoke-test.sh` 與宿主側整合測試分工

- **容器內 `scripts/smoke-test.sh`**（單一 `docker run --entrypoint /bin/bash` 容器內執行，讀取 `flag_value CODEX_RELEASE`、`INSTALL_CODEX`、`INSTALL_RTK`）：
  - `INSTALL_CODEX=true`：驗證 `codex --version`、`/etc/codex/requirements.toml` (`644`)、`daemon_updates = false`、`/opt` (`root:root 1777`) 與 `/opt/codex` (`root:root go-w`) 防非 root (`node`) 竄改；驗證 `align_codex_daemon_package` 全部路徑信任、鎖檔安全、`/proc/self/fd` 三狀態、非 root `0555` fast path/降級、真實 Codex `0.174.0` `install.lock` 阻塞與外部同 inode 持鎖逾時降級；驗證 `init_home_agent_links_safe`、`GIT_CONFIG_GLOBAL` 四態淨化與 `configure_git_identity_safe`（含非 root 可讀異主檔保留、supplementary group／setgid GID 保留與失敗保留原檔，以及有／無 `.gitconfig` 搭配 `$XDG_CONFIG_HOME/git/config` 行為）；驗證真實 entrypoint + daemon 執行與繞過入口。
  - `INSTALL_RTK=true`：驗證 `/opt/rtk` 可重現性（重複生成比對全部 9 檔）、`RTK_TELEMETRY_DISABLED=1` 與 `0` 在預設與自訂可寫／唯讀 `XDG_CONFIG_HOME` 之實際生效值、`sync_rtk_templates_safe`（既有自訂靜態檔完整保留、同內容靜默略過、`renameat2(RENAME_NOREPLACE)` 全程 `st_nlink == 1`、三 agent 全陣列嚴格 `PreToolUse` schema、`read_bounded_fd` 增長中檔案與 `st_size` 不符讀取、指令檔原子替換故障注入與異主既有檔保留），以及 `rtk hook codex`/`claude`/`copilot`/`opencode` 執行與 `opencode/rtk.ts` 語法・安裝路徑檢查（明註真實 OpenCode LLM session 執行期 plugin 事件屬離線 smoke 範圍外）。
  - `INSTALL_CODEX != "true"` / `INSTALL_RTK != "true"`：以 `[ -e "$p" ] || [ -L "$p" ]` 驗證關閉功能之產物皆不存在。
- **宿主側整合測試**（於 `tasks.md` 3.2 與 3.3 執行）：涵蓋真實 `coding-agent` launcher 就緒／零 zombie／`docker stop`、真正缺失 `/home/coding-agent` 首次啟動、`prepare_herdr_core_state`（官方獨立掛載 + `hc server` 就緒、巢狀目錄與單檔 bind mount 零改動與 `fdinfo` 故障依 strict 模式處理）、`/workspaces/<name>` 原屬 root 工作區可寫與 symlink／硬連結／巢狀子掛載回歸、`/opt` 於 `fdinfo` 不可用且缺失根時零寫入、`/opt` 受管掛載根 vs 非掛載白名單根與重開可用 FD 權限修復、既有 root 擁有 `history.db` 於 `host-user` 下保留內容並正常讀寫、root 與非 root 全入口 `GIT_CONFIG_GLOBAL` 四態與 XDG Git config 測試、全流程巢狀・單檔 bind mount 與 `fdinfo` 故障注入、三入口 `XDG_*` 與 `HOST_HOME` 覆寫回歸、跨 UID 兩階段停機恢復、顯式 `TARGET_UID`/`TARGET_GID` 舊版 symlink 原子遷移、真實 `:ro` named volume，以及 `INSTALL_CODEX=false` 與 `INSTALL_CODEX=true, INSTALL_RTK=false` 兩張裁剪映像檔驗證。

## Risks / Trade-offs

- **[Risk] 混合版本並行期間（舊映像檔容器與新映像檔容器同時共用 `codex_setting` volume），舊容器的 `pid-update-loop` 仍可能改寫共享 `current` 或下載／修剪 `releases/`** → Mitigation: 明確列為不保證一致性的過渡限制，Migration Plan 要求先停止所有舊映像檔容器再以新映像檔重建。
- **[Risk] 為避免丟失使用者自訂內容，既有與模板不同的靜態目標檔（`RTK.md`、`copilot-instructions.md`、`rtk.ts`）不會自動覆蓋，升級 `RTK_VERSION` 後若需刷新未自訂的舊版靜態檔須由操作者手動移除後重啟** → Mitigation: 印出明確警告提示差異與保留行為，優先確保絕不破壞使用者自訂檔案。
- **[Risk] 同步 `sync_rtk_templates_safe` 在核心態不可中斷 D-state I/O 下無法被 `SIGALRM` 強制打斷** → Mitigation: 對一般可中斷操作以 `1 MiB + 1 byte` 實際有界讀取與 `5 秒` 預算收斂並降級，將核心態 D-state 限制明確列於規格與設計邊界。
- **[Risk] 離線 smoke test 可驗證 `rtk hook codex|claude|copilot|opencode` 二進位解析與改寫能力及 `opencode/rtk.ts` 語法・安裝路徑・可重現性，但無法在無 API 憑證的離線容器內驗證真實 OpenCode／Claude／Copilot CLI 宿主 runtime 的實際事件載入、跨來源合併與觸發次數** → Mitigation: 於規格與設計明確限縮離線驗證聲明，且明列 repository／plugin／enterprise policy 等非使用者層外部 hook 來源超出入口去重範圍（使用者應避免於外部層重複設定 RTK hook）。
- **[Risk] 容器內無法跨引擎驗證掛載來源，指定受管可寫掛載點（HOME 6 路徑 + `/opt/nvim-{data,state,cache}` 3 路徑 + `${XDG_STATE_HOME}/herdr-core` + `/workspaces/<name>` 直接工作區）若被使用者掛載敏感共享宿主目錄，權限修復將涵蓋其中原屬 root／單連結正規檔** → Mitigation: 於 Proposal、Spec 與 Design 明確宣告信任邊界，拒絕所有其他 `/opt/*` 獨立掛載與全部巢狀／單檔子掛載，並排除 `.ssh`、symlink 與硬連結。
- **[Risk] `replace_existing_file_atomic` 僅保留標準 POSIX `(uid, gid, mode)`，不保留 POSIX ACL 或 xattr；且 POSIX `rename(2)` 無法防止非協作外部進程在檢查與替換之間同時修改既有檔案** → Mitigation: 缺失新檔已全面改採 `renameat2(RENAME_NOREPLACE)`（全程 `st_nlink == 1`），並明確記錄 metadata 與非協作並發邊界。

## Migration Plan

1. **建置與驗證**：
   - 依 `tasks.md` 完成修改並通過預設映像檔、`INSTALL_CODEX=false` 映像檔、`INSTALL_CODEX=true, INSTALL_RTK=false` 映像檔，以及宿主側全入口功能與安全整合驗證。
2. **停止所有舊映像檔容器並以新映像檔重建（不可僅執行 `docker restart`）**：
   - 先**停止所有**掛載同一個 `codex_setting` volume 的舊映像檔容器（含 `coding-agent` 與所有 `herdr-machine` 具名容器），確認無舊容器與舊 `pid-update-loop` 殘留。
   - 接著以新映像檔**重建**容器（例如 `scripts/herdr-machine.sh start --replace` 或重新建立 `coding-agent` 容器）。
3. **驗證容器內版本一致（含啟動前提）**：
   - 檢查重建後容器的啟動 stderr，確認無對齊或 RTK 同步降級警告。
   - 於容器內執行 `codex --version`（應為 `codex-cli <CODEX_RELEASE>`）。
   - 因容器入口不會預先啟動 Codex daemon，先顯式執行 `codex app-server daemon start`，再執行 `codex app-server daemon version`（確認三項版本皆等於 `<CODEX_RELEASE>`）、檢查 daemon 行程之 `/proc/<pid>/exe` 位於 `/opt/codex/packages/standalone/releases/<CODEX_RELEASE>-`、並以 `ps aux | grep pid-update-loop` 確認無背景更新行程；若暫不需常駐 daemon，驗證完可視需求執行 `codex app-server daemon stop`。
4. **若需由 `host-user` 模式永久切回 `root` 模式共用既有 `codex_setting` volume（兩階段先驗後改之安全恢復）**：
   - 前提：先停止**所有**掛載或存取 `codex_setting` 的容器與宿主進程，確認期間無其他寫入者，並在宿主側確認該受信任本機 Docker named volume 無任何子掛載。
   - **範圍說明**：僅驗證並修復**所有將修改的 4 個信任檢核目標**（volume 根目錄 `/mnt/codex`、以及實際存在之 `packages`、`packages/app-server-daemon` 與頂層 `install.lock`），**不遍歷 `releases/` 或其他使用者資料**；階段一先非破壞性完整驗證（含 `install.lock` 的 `mnt_id` 與 `st_nlink == 1`），階段二全數通過才套用並附盡力 LIFO 回滾與冪等重試：
     ```sh
     docker run --rm -v codex_setting:/mnt/codex --entrypoint /usr/bin/python3 codeing-agent-devcontainer:standalone -c '
     import os, stat
     DFLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_DIRECTORY
     def mnt_id(fd):
         for line in open(f"/proc/self/fdinfo/{fd}"):
             if line.startswith("mnt_id:"):
                 return line.split(":", 1)[1].strip()
         raise RuntimeError("mnt_id unavailable")
     fds = []
     try:
         root_fd = os.open("/mnt/codex", DFLAGS)
         fds.append(("dir", root_fd, os.fstat(root_fd)))
         root_mid = mnt_id(root_fd)
         cur = root_fd
         for sub in ("packages", "app-server-daemon"):
             try:
                 nxt = os.open(sub, DFLAGS, dir_fd=cur)
             except FileNotFoundError:
                 cur = None
                 break
             if mnt_id(nxt) != root_mid:
                 os.close(nxt)
                 raise SystemExit(f"refusing sub-mount at {sub}")
             fds.append(("dir", nxt, os.fstat(nxt)))
             cur = nxt
         if cur is not None:
             try:
                 pfd = os.open("install.lock", os.O_PATH | os.O_NOFOLLOW, dir_fd=cur)
             except FileNotFoundError:
                 pfd = None
             if pfd is not None:
                 try:
                     st = os.fstat(pfd)
                     if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or mnt_id(pfd) != root_mid:
                         raise SystemExit(f"refusing unsafe install.lock (mode={oct(st.st_mode)}, nlink={st.st_nlink})")
                     lfd = os.open(f"/proc/self/fd/{pfd}", os.O_RDONLY | os.O_NONBLOCK)
                     lst = os.fstat(lfd)
                     if (lst.st_dev, lst.st_ino) != (st.st_dev, st.st_ino) or lst.st_nlink != 1 or mnt_id(lfd) != root_mid:
                         os.close(lfd)
                         raise SystemExit("install.lock identity changed during reopen")
                     fds.append(("lock", lfd, lst))
                 finally:
                     os.close(pfd)
         applied = []
         try:
             for kind, fd, st in fds:
                 orig = (st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode))
                 applied.append((fd, orig))
                 os.fchown(fd, 0, 0)
                 os.fchmod(fd, 0o600 if kind == "lock" else (orig[2] & ~0o022))
         except OSError:
             for fd, (u, g, m) in reversed(applied):
                 try:
                     os.fchown(fd, u, g)
                     os.fchmod(fd, m)
                 except OSError:
                     pass
             raise
     finally:
         for _, fd, _ in fds:
             os.close(fd)
     '
     ```
5. **（選用）將舊版 `AGENTS.md`/`CLAUDE.md` symlink 原子遷移為顯式指定目標 UID/GID 之正規檔以啟用 RTK 指令引用**：
   - 前提：先停止所有存取 `codex_setting`／`claude_setting` 之容器與程序，確認 volume 可寫且無並行寫入者；操作者必須顯式傳入實際目標容器帳號之 `TARGET_UID` 與 `TARGET_GID`（`root` 模式傳 `0`/`0`，`host-user` 模式傳 `$(id -u)`/`$(id -g)`）；若未指定、volume 唯讀、目標非舊版受管 symlink 或父目錄 owner 與 `TARGET_UID` 不符（除非顯式加上 `ALLOW_PARENT_UID_MISMATCH=1`），腳本以非零退出並完整保留原狀：
     ```sh
     # 1) Codex (codex_setting -> AGENTS.md)
     docker run --rm -e TARGET_UID="$(id -u)" -e TARGET_GID="$(id -g)" -v codex_setting:/mnt/target --entrypoint /usr/bin/python3 codeing-agent-devcontainer:standalone -c '
     import os, secrets, stat
     tuid = int(os.environ["TARGET_UID"])
     tgid = int(os.environ["TARGET_GID"])
     DFLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_DIRECTORY
     base_fd = os.open("/mnt/target", DFLAGS)
     tmp = f".AGENTS.md.migrate.{os.getpid()}.{secrets.token_hex(4)}"
     try:
         dir_st = os.fstat(base_fd)
         if dir_st.st_uid != tuid and os.environ.get("ALLOW_PARENT_UID_MISMATCH") != "1":
             raise SystemExit(f"refusing: parent uid={dir_st.st_uid} != TARGET_UID={tuid} (set ALLOW_PARENT_UID_MISMATCH=1 to override)")
         lst = os.lstat("AGENTS.md", dir_fd=base_fd)
         if not stat.S_ISLNK(lst.st_mode) or os.readlink("AGENTS.md", dir_fd=base_fd) != "/opt/coding-agent/instructions.md":
             raise SystemExit("skip: target is not legacy /opt/coding-agent/instructions.md symlink")
         tfd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o644, dir_fd=base_fd)
         try:
             os.write(tfd, b"@/opt/coding-agent/instructions.md\n")
             os.fchown(tfd, tuid, tgid)
             os.fchmod(tfd, 0o644)
             os.fsync(tfd)
         finally:
             os.close(tfd)
         os.replace(tmp, "AGENTS.md", src_dir_fd=base_fd, dst_dir_fd=base_fd)
         st = os.lstat("AGENTS.md", dir_fd=base_fd)
         assert stat.S_ISREG(st.st_mode) and (st.st_uid, st.st_gid) == (tuid, tgid) and (stat.S_IMODE(st.st_mode) & 0o022) == 0
     except Exception:
         try:
             os.unlink(tmp, dir_fd=base_fd)
         except OSError:
             pass
         raise
     finally:
         os.close(base_fd)
     '

     # 2) Claude (claude_setting -> claude/CLAUDE.md)
     docker run --rm -e TARGET_UID="$(id -u)" -e TARGET_GID="$(id -g)" -v claude_setting:/mnt/target --entrypoint /usr/bin/python3 codeing-agent-devcontainer:standalone -c '
     import os, secrets, stat
     tuid = int(os.environ["TARGET_UID"])
     tgid = int(os.environ["TARGET_GID"])
     DFLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_DIRECTORY
     base_fd = os.open("/mnt/target", DFLAGS)
     dir_fd = os.open("claude", DFLAGS, dir_fd=base_fd)
     tmp = f".CLAUDE.md.migrate.{os.getpid()}.{secrets.token_hex(4)}"
     try:
         dir_st = os.fstat(dir_fd)
         if dir_st.st_uid != tuid and os.environ.get("ALLOW_PARENT_UID_MISMATCH") != "1":
             raise SystemExit(f"refusing: parent uid={dir_st.st_uid} != TARGET_UID={tuid} (set ALLOW_PARENT_UID_MISMATCH=1 to override)")
         lst = os.lstat("CLAUDE.md", dir_fd=dir_fd)
         if not stat.S_ISLNK(lst.st_mode) or os.readlink("CLAUDE.md", dir_fd=dir_fd) != "/opt/coding-agent/instructions.md":
             raise SystemExit("skip: target is not legacy /opt/coding-agent/instructions.md symlink")
         tfd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o644, dir_fd=dir_fd)
         try:
             os.write(tfd, b"@/opt/coding-agent/instructions.md\n")
             os.fchown(tfd, tuid, tgid)
             os.fchmod(tfd, 0o644)
             os.fsync(tfd)
         finally:
             os.close(tfd)
         os.replace(tmp, "CLAUDE.md", src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
         st = os.lstat("CLAUDE.md", dir_fd=dir_fd)
         assert stat.S_ISREG(st.st_mode) and (st.st_uid, st.st_gid) == (tuid, tgid) and (stat.S_IMODE(st.st_mode) & 0o022) == 0
     except Exception:
         try:
             os.unlink(tmp, dir_fd=dir_fd)
         except OSError:
             pass
         raise
     finally:
         os.close(dir_fd)
         os.close(base_fd)
     '
     ```
6. **選擇性回收舊 volume 空間（僅限受信任本機 Docker named volume，且須由管理員先人工確認並停用全部存取者）**：
   - 前提：先停止**所有**掛載或存取 `codex_setting` 的容器與宿主進程、確認期間無自動重啟或新容器啟動，並**在宿主側確認 `packages/app-server-daemon/` 下無任何額外 bind mount 或子掛載**（注意：`stat -c %d` 與 `rm --one-file-system` 僅提供**跨不同裝置保護**，無法偵測同一檔案系統內的 bind mount，且受 mount propagation 影響容器內可見掛載拓樸可能與宿主不同）。自訂 `CODEX_HOME` 或外部掛載路徑不適用下方範例。
   - **步驟 A（唯讀人工檢核）**：
     ```sh
     docker run --rm -v codex_setting:/mnt/codex:ro --entrypoint /bin/sh codeing-agent-devcontainer:standalone -eu -c '
       ls -la /mnt/codex/packages /mnt/codex/packages/app-server-daemon
       readlink /mnt/codex/packages/app-server-daemon/current
       stat -c "%d %F %n" /mnt/codex/packages/app-server-daemon /mnt/codex/packages/app-server-daemon/releases 2>/dev/null || true
     '
     ```
   - **步驟 B（宿主側確認無子掛載與無其他存取者後回收，附跨不同裝置保護）**：
     ```sh
     docker run --rm -v codex_setting:/mnt/codex --entrypoint /bin/sh codeing-agent-devcontainer:standalone -eu -c '
       base=/mnt/codex/packages/app-server-daemon
       [ ! -L /mnt/codex/packages ] && [ -d /mnt/codex/packages ]
       [ ! -L "$base" ] && [ -d "$base" ]
       [ "$(readlink "$base/current")" = "/opt/codex/packages/standalone/current" ]
       base_dev="$(stat -c %d "$base")"
       if [ -e "$base/releases" ] || [ -L "$base/releases" ]; then
         [ ! -L "$base/releases" ] && [ -d "$base/releases" ]
         [ "$(stat -c %d "$base/releases")" = "$base_dev" ]
         rm -rf --one-file-system "$base/releases"
       fi
       rm -f "$base/auto-update-version" "$base/selection-history"
     '
     ```
7. **Rollback**：
   - 還原 `config/codex/requirements.toml`、`agent/Dockerfile`、`agent/lib/common.sh`、`agent/herdr-entrypoint.sh`、`agent/herdr-remote-entrypoint.sh`、`agent/nvim-entrypoint.sh` 與 `scripts/smoke-test.sh` 並重建映像檔。
   - 停止所有掛載 `codex_setting` 的容器並以還原後的映像檔**重建**。
   - 若要恢復由 Codex 自行下載與管理 daemon 套件，先確認所有相關容器已停止或已執行 `codex app-server daemon stop`，移除共用 volume 中該 symlink（`rm -f ~/.codex/packages/app-server-daemon/current`），再啟動 `codex app-server daemon start`。
