# codex-runtime Specification

## Purpose

定義容器內 Codex CLI 與 `app-server-daemon` 的系統層更新停用策略、全入口防非 root 與啟動期 symlink／硬連結／巢狀掛載／`herdr-core`／`/workspaces`／Git identity 寫入竄改保護、建置期 RTK 模板無破壞性有界同步、啟動期無破壞性原子對齊與明確信任／降級／並行邊界、功能裁剪及自動化驗證之可觀測行為契約。

## Requirements

### Requirement: 系統層策略停用 Codex daemon 更新

當 `INSTALL_CODEX=true` 時，容器映像檔 SHALL 於 `/etc/codex/requirements.toml` 提供受版控管理的系統層設定，宣告 `[features]` 下的 `daemon_updates = false`（檔案 `root:root 0644`、目錄 `/etc/codex` `root:root 0755`），使所有啟動方式與帳號皆停用 daemon 自動更新與手動更新。

#### Scenario: 預設建置停用 daemon_updates 且不啟動 updater

- **WHEN** 以 `INSTALL_CODEX=true` 建置映像檔並執行 `codex app-server daemon start`（無論是否經由容器預設入口或使用自訂 `CODEX_HOME`）
- **THEN** `/etc/codex/requirements.toml` SHALL 存在且可被所有使用者讀取，且 `codex features list` SHALL 回報 `daemon_updates` 為 `false`
- **AND** 背景行程 SHALL 不包含 `pid-update-loop`，且執行 `codex app-server daemon update` SHALL 以非零退出並回報更新已被 managed policy 停用

#### Scenario: 非 root host-user 模式讀取策略且無法覆寫

- **WHEN** 以 `CODING_AGENT_AS_HOST_USER=true` 的非 root 帳號執行 `codex`
- **THEN** 該帳號 SHALL 能讀取 `/etc/codex/requirements.toml` 並套用 `daemon_updates = false`
- **AND** 非 root 帳號 SHALL 無法修改、刪除或替換 `/etc/codex/requirements.toml`

### Requirement: 映像檔內建 Codex 套件於所有入口防止非 root 竄改

當 `INSTALL_CODEX=true` 時，`/opt/codex` 及其內容 SHALL 維持 `root:root` 且對非 root 唯讀，`/opt` SHALL 維持 `root:root 1777`（sticky bit），且當 `INSTALL_RTK=true` 時 `/opt/rtk` 及其建置期可重現設定與模板 SHALL 維持 `root:root` 唯讀（`0755`/`0644`，`INSTALL_RTK=false` 時不建立 `/opt/rtk`）；所有容器入口（含 `herdr-core`、`/workspaces` 權限修復與 Git identity 寫入）MUST NOT 因 `XDG_*`、`HOST_HOME`、`GIT_CONFIG_GLOBAL`、`usermod` 或目錄內 symlink、硬連結與巢狀／單檔掛載而改動受保護路徑或非受管掛載；`HOST_HOME` 非法或守衛不變量無法建立時 SHALL fail closed。

#### Scenario: 全入口覆寫 XDG 變數、/opt/* 與 herdr-core 狀態初始化皆遵守前置 mnt_id 與防竄改契約

- **WHEN** 分別以 `CODING_AGENT_AS_HOST_USER=true`（含 `gosu` 重執行、將 `/opt/venv` 或 `/opt/nvim-cache` 預置為指向 `/etc/codex` 之 symlink、於受管 `/opt/nvim-data`・`/opt/nvim-state/nvim` 內預置指向 `/etc/codex` 或 `/opt/codex` 之 symlink・硬連結・巢狀子掛載、於非掛載白名單之 `/opt/gh` 或 `/opt/venv` 掛載獨立 bind mount、於官方掛載之 `${XDG_STATE_HOME}/herdr-core` 內預置巢狀目錄或單檔 bind mount，以及 `/proc/self/fdinfo` 不可用且 `/opt` 必要根、state base 或 `herdr-core` 缺失之測試）、root 預設 `herdr-entrypoint`（無自訂指令）與 `nvim-entrypoint` 啟動容器，且測試合法缺失白名單 `$HOME` XDG 目錄與非法 `XDG_*`（`/opt`、`/opt/codex`、`/etc/codex`、symlink、`$HOME/.codex`）
- **THEN** 合法白名單變數 SHALL 在 `gosu` 前後保留並以最小權限 `0755` 安全建立缺失子目錄；非法 `XDG_*` SHALL 於 `prepare_herdr_core_state` 前重設回 `/opt/nvim-*`；`/opt` 權限修復 SHALL 先取得並驗證 `/opt` FD 之 `opt_mnt_id` 後才執行任何 `fchmod` 或 `mkdir`（`fdinfo` 不可用時零寫入），僅允許 `/opt/nvim-data`、`/opt/nvim-state`（排除 `herdr-core`）與 `/opt/nvim-cache` 作為獨立掛載根（其餘 `/opt/*` 根限定於 `opt_mnt_id`），並透過 `/proc/self/fd/<pfd>` 重開可用 FD 執行正規檔 `fchmod`/`fchown`；`ensure_safe_xdg_dir` 與 `prepare_herdr_core_state` SHALL 依目標自 `/` 逐層比對各元件之 `mnt_id`——`/opt/nvim-cache`、`/opt/nvim-data`、`/opt/nvim-state` 各自可為官方獨立掛載根，`$HOME/.cache` 須等於 `home_mnt_id`，`$HOME/.local` 可為官方獨立掛載根（`local_mnt_id`）且 `$HOME/.local/share` 與 `$HOME/.local/state` 須等於 `local_mnt_id`（嚴格拒絕非授權子掛載，且 `fdinfo` 不可用時不建立缺失目錄、父目錄 metadata 不變）；`prepare_herdr_core_state` 僅於 `base_dir` 通過掛載驗證後才允許既有 `herdr-core` 根本身為官方獨立掛載（維持正常 `hc server` 就緒），並於 Phase 1 任何鎖定或修改前先完成全樹 `mnt_id` 預檢以拒絕內部巢狀目錄或單檔 bind mount（遇異常時零改動並依 `CODING_AGENT_HC_STATE_STRICT` 回傳失敗或警告降級）
- **AND** `/opt` SHALL 維持 `root:root 1777`、`/opt/rtk`（啟用 RTK 時）維持 `root:root 0755`、`/opt/codex`、`/etc/codex` 與外部掛載哨兵內容・擁有權・權限皆完全未動，`$HOME/.codex` 不被改為 `0777`，且非 root 帳號仍能正常執行 `codex` 與使用受管可寫目錄

#### Scenario: HOST_HOME 白名單、缺失家目錄建立、/workspaces 權限修復與全流程掛載邊界防護

- **WHEN** 以 `CODING_AGENT_AS_HOST_USER=true` 啟動容器，分別測試：(a) 尚未存在且未預掛子 volume 之全新 `/home/coding-agent` 首次啟動與既有 `/home/coding-agent`（含 UID 衝突帳號、6 個指定受管狀態目錄、唯讀 `.ssh`、非受管路徑 bind mount、以及位於 `.claude_setting/claude`、`.agents/skills`、`.config/openspec` 或 dotfile 上之巢狀／單檔 bind mount），(b) 於 `/workspaces/<name>` 預置原屬 `root` 之正規檔與目錄（驗證正常工作區可寫）、指向 `/etc/codex/requirements.toml` 或 `/opt/codex` 之 symlink、硬連結（`st_nlink > 1`）與巢狀子掛載，(c) 非法 `HOST_HOME` 與 `$HOST_HOME` 內 symlink／硬連結／FIFO／特殊檔，或 (d) 執行任何寫入前 `/proc/self/fdinfo` 不可用或缺少 `mnt_id`
- **THEN** 合法 `/home/<name>` 尚未存在時 SHALL 先以已驗證 `/home` FD（`home_root_mnt_id`）原子建立 `<name>` 並驗證後再開啟 `home_fd`（不以 `usermod -m`/`useradd -m` 搬移舊家目錄），正確複製 `/root` 骨架與 `.oh-my-zsh`、保留既有 git 設定與 6 個指定受管目錄之可寫性；`/workspaces` 權限修復 SHALL 以 `O_NOFOLLOW | O_DIRECTORY`、`mnt_id`、`O_PATH | O_NOFOLLOW`、`st_nlink == 1` 與 `/proc/self/fd/<pfd>` 重開僅修正 `/workspaces` 與直接子工作區（maxdepth 2）內原屬 `root` 之單連結項目，絕不跟隨 symlink、不改硬連結目標、不跨入巢狀子掛載且於唯讀掛載或 `fdinfo` 不可用時安全警告跳過
- **AND** 非法 `HOST_HOME` SHALL 在任何 `usermod`/`mkdir`/`chown` 前以非零 fail closed；`$HOST_HOME` 與 `/workspaces` 內 symlink／硬連結／FIFO／特殊檔／巢狀掛載 SHALL 不改動 `/opt`、`/opt/codex`、`/etc/codex` 與外部哨兵且不阻塞

#### Scenario: common_init 處理 GIT_CONFIG_GLOBAL 四態、保留 Git 原生 XDG 行為並安全設定 Git identity

- **WHEN** 在 `root` 或非 root 模式啟動容器（涵蓋傳入與未傳入 `GIT_USER_NAME`／`GIT_USER_EMAIL`，以及有／無 `$HOME/.gitconfig` 搭配既有 `$XDG_CONFIG_HOME/git/config`），分別測試 `GIT_CONFIG_GLOBAL` 之四種狀態：(a) 未設定，(b) 已設定為空字串（`GIT_CONFIG_GLOBAL=""`），(c) 已設定為確切字面 `"$HOME/.gitconfig"`（不含中間 symlink），(d) 已設定為其他路徑或含中間 symlink 之路徑（如 `/etc/codex/requirements.toml`、`/tmp/link/.gitconfig` 或外部可寫檔）；並測試既有 `$HOME/.gitconfig` 為同主單連結正規檔（含 supplementary group／setgid 父目錄）、可讀但異主既有檔（非 root 模式），以及指向 `/etc/codex/requirements.toml` 之 symlink、硬連結或單檔 bind mount
- **THEN** 狀態 (a) 與 (c) SHALL 無警告保留；狀態 (b) 與 (d) SHALL 在入口父 shell 環境中印出警告並執行 `unset GIT_CONFIG_GLOBAL`（無論是否提供 Git identity），避免空字串導致 Git 回傳退出碼 128 或將 `git config --global` 導向外部非法路徑；當傳入 `GIT_USER_NAME`/`GIT_USER_EMAIL` 且目標安全時，入口 SHALL 專一寫入驗證通過之 `$HOME/.gitconfig`（全分支發布前驗證保留原 POSIX `(uid, gid, mode)`），使後續 `git config --global` 優先採用並寫入 `$HOME/.gitconfig`；未傳入 identity 且無 `$HOME/.gitconfig` 時：狀態 (a)/(b)/(d)（`GIT_CONFIG_GLOBAL` 最終為未設定）SHALL 保留 Git 原生讀取／使用既有 `$XDG_CONFIG_HOME/git/config` 行為，狀態 (c)（顯式保留 `GIT_CONFIG_GLOBAL="$HOME/.gitconfig"`）則 SHALL 維持 Git 顯式覆寫之原生語義（僅以 `$HOME/.gitconfig` 為唯一 global 來源、不回退 XDG 檔，缺失該檔時 `git config --global --list` 回傳 128、`--get` 回傳 1，寫入則新建 `$HOME/.gitconfig`）
- **AND** 非 root 遇可讀但異主既有檔或無法保留原 GID／mode，以及遇 `.gitconfig` symlink／硬連結／單檔掛載時 SHALL 印警告並保持原檔與受保護路徑（內容・uid・gid・mode）完全未受改動

#### Scenario: INSTALL_RTK=true 時 common_init 區分純連結槽位與可追加指令檔並以無破壞性有界建置期模板同步 RTK

- **WHEN** 在 `INSTALL_RTK=true` 映像檔以 `root` 或非 root 模式執行 `common_init`（含預設 `XDG_CONFIG_HOME=/opt`、自訂／唯讀 `XDG_CONFIG_HOME`、`RTK_TELEMETRY_DISABLED=0` 覆寫、管線捕獲輸出與 `CODING_AGENT_ZOMBIE_FIX=1`），分別測試：(a) 全新空 HOME 首次與第二次重複啟動，(b) 既有單連結正規指令檔（含非 root 可讀異主檔）、含使用者自訂內容之既有靜態目標檔（`RTK.md`、`copilot-instructions.md`、`rtk.ts`）、含使用者自訂欄位／其他事件之 `hooks.json`/`settings.json`/`rtk-rewrite.json`（以及無效 JSON、無效巢狀項目、超過 `1 MiB` 或讀取中增長之檔案、可中斷逾時／寫入失敗與舊版 `/opt/coding-agent/instructions.md` symlink），以及 (c) 於純連結槽位或指令檔與 RTK 目標預置異常／懸空 symlink、硬連結（`st_nlink > 1`）、非 symlink 實體項目（純連結槽位）或巢狀／單檔掛載
- **THEN** 全新空 HOME 首次啟動 SHALL 以 Linux `renameat2(..., RENAME_NOREPLACE)` 原子發布（全程維持 `st_nlink == 1`、不覆寫既有項且中斷不殘留雙連結）建立含 `@/opt/coding-agent/instructions.md` 之正規 `.codex/AGENTS.md` 與 `.claude_setting/claude/CLAUDE.md`，並自建置期可重現且經校驗之唯讀 `/opt/rtk/templates/`（不含暫存路徑、無 `history.db`、正規化時間戳）於每檔實際最多讀取 `1 MiB + 1 byte` 與可中斷操作 `5 秒` 預算內同步發布缺失檔（不啟動背景子行程、完成後管線乾淨 EOF 且零 zombie），零警告產出 `RTK.md`、`hooks.json`、Claude 設定、`rtk.ts` 與單次 `@.../RTK.md` 追加；既有靜態目標檔內容與模板相同時 SHALL 靜默略過、內容不同時 SHALL 印警告並完整保留使用者檔案絕不覆蓋；既有單連結正規 `AGENTS.md`/`CLAUDE.md` 之追加與合法 JSON 合併皆 SHALL 採同目錄暫存檔於所有分支驗證保留原 POSIX `(uid, gid, mode)` 並以 `os.replace` 原子替換（非 root 遇異主檔或無法保留原 GID／mode、逾時或寫入失敗時印警告保留原檔完整）；`root` 與非 root 在預設環境下經 `RTK_TELEMETRY_DISABLED=1` 與 `/opt/rtk/config.toml` 自動停用 telemetry（不覆寫自訂 `XDG_CONFIG_HOME` 檔案；設 `RTK_TELEMETRY_DISABLED=0` 僅解除環境覆寫，實際狀態仍受對應 `rtk/config.toml` 控制）；既有合法 JSON 檔 SHALL 依各 agent 全陣列與巢狀欄位精確 `PreToolUse` schema 結構化合併並保留使用者欄位（去重保證限定於預檢至發布期間無非協作外部寫入者之前提，僅涵蓋所列字面形式與靜態 RTK token／包裝命令［如 `env rtk hook ...`］啟發式偵測，不涵蓋任意動態 shell 腳本與外部來源［repository、plugin、enterprise policy］；Codex/Claude 掃描目標檔全部 `PreToolUse` matcher；Copilot 僅管理預設 `$_home/.copilot`［偵測到非預設 `COPILOT_HOME` 時 SHALL 印警告跳過不寫入］，於建立任何缺失目錄或修改目標檔前先以既有父目錄 FD 唯讀預檢 `$_home/.copilot/settings.json` 頂層 `hooks` 與既有 `hooks/*.json`［最多 64 檔，安全確認缺失之 `.copilot` 或 `hooks` 視為空集合、絕不先建目錄］，產出三態 `clean`／`has_rtk`／`undeterminable`：僅當預檢為 `clean`、目標事件精確含 1 筆符合封閉鍵白名單之確定等價受管項且無任何其他 RTK／包裝／可疑項或跨 matcher／跨事件衝突時 SHALL 靜默略過；凡預檢為 `has_rtk` 或 `undeterminable`［無論目標檔缺失、已達確定等價或未等價］、目標檔同時含確定等價項與任何其他／包裝 RTK 項或重複等價項、遇非精確 `Bash`／省略 matcher 之 RTK 項、Copilot `preToolUse` 鍵［含 RTK 或僅含 `preToolUse` 而缺 `PreToolUse`］、含包裝命令或無法靜態判定等價修飾欄位之 RTK hook、無效 JSON、任一非法巢狀項目、版本不相容、超過 `1 MiB` 讀取上限、可中斷逾時／I/O 失敗時，SHALL 印警告並零修改保留現狀［不建缺失目錄且父目錄 metadata 不變］）；舊版 `/opt/coding-agent/instructions.md` symlink SHALL 靜默保留且不修改共用檔（僅略過對該 symlink 追加 `@.../RTK.md`，仍安裝 `RTK.md` 與 `hooks.json`）
- **AND** 異常／懸空 symlink、純連結槽位之既有非 symlink、硬連結與越界掛載 SHALL 輸出警告至 stderr 並保持原狀；RTK 同步本身 SHALL 不寫入 `/opt/rtk` 或 `/opt/nvim-data/rtk/history.db`（於 `root` 模式該資料庫內容・owner・mode 皆完全未變；於 `host-user` 模式 `fix_opt_writable_tree_safe` 保留合法單連結正規 `history.db` 及 SQLite sidecar 之完整內容，僅於原為 `root` 擁有時透過重開可用 FD 修正所有權／權限使 `$HOST_USER` 可正常讀寫，對任何 symlink／硬連結／子掛載哨兵零改動）

### Requirement: 啟動期以無破壞性原子方式對齊 daemon 套件

當 `/opt/codex/packages/standalone/current/bin/codex` 可執行且經由容器入口初始化時，針對符合信任檢核且可寫之 `${CODEX_HOME:-$HOME/.codex}`（於需重開既有 `install.lock` 時具 Linux `O_PATH` 與可用 `/proc/self/fd`），入口 SHALL 在協作鎖保護下原子對齊 `packages/app-server-daemon/current` 至 `/opt/codex/packages/standalone/current`，且在無無視鎖之非協作外部寫入者下 MUST NOT 刪除或覆寫既有 `releases/`、更新紀錄或使用者檔案。

#### Scenario: 全新 Codex 資料目錄經入口啟動新 daemon 不重複複製套件

- **WHEN** 在無已運行 daemon 的前提下，以全新的可信持久化 `CODEX_HOME` 經由容器入口初始化且對齊成功後執行 `codex app-server daemon start`
- **THEN** `$CODEX_HOME/packages/app-server-daemon/current` SHALL 指向 `/opt/codex/packages/standalone/current`
- **AND** `codex app-server daemon version` 回報的 `cliVersion`、`managedCodexVersion` 與 `appServerVersion` SHALL 皆等於 `CODEX_RELEASE`，daemon 執行檔實際路徑位於 `/opt/codex/packages/standalone/releases/`，且 `$CODEX_HOME/packages/app-server-daemon/releases` SHALL NOT 被建立

#### Scenario: 既有 volume 保留舊 releases 與使用者資料並供後續新建或重啟之 daemon 切換版本

- **WHEN** 在無非協作外部改寫且對齊成功的前提下，掛載包含舊 `packages/app-server-daemon/releases/0.180.0-...`、`auto-update-version`、`selection-history`、指向舊版的 `current` symlink 與使用者 `config.toml` 的可信 `codex_setting` volume 啟動新容器
- **THEN** 入口 SHALL 僅將 `current` 原子切換為指向 `/opt/codex/packages/standalone/current`，保留既有 `releases/`、`auto-update-version`、`selection-history` 與 `config.toml` 內容不變
- **AND** 在無先前已運行舊 daemon 存活（或執行 `codex app-server daemon restart`）的情況下，新建立的 daemon SHALL 執行映像檔內建的 `CODEX_RELEASE` 版本；若本機原有舊 daemon 已於記憶體中運行，對齊動作 SHALL NOT 強制中止該既有行程

#### Scenario: 升級映像檔 CODEX_RELEASE 重建容器後自動同步新版本

- **WHEN** 在所有舊映像檔容器皆已停止（無舊版 `pid-update-loop` 改寫共享 volume）、對齊已成功且未被後續外部寫入更改、且無沿用舊 daemon 行程的前提下，維護者更新 `CODEX_RELEASE`、重建映像檔並以新映像檔重建容器
- **THEN** `packages/app-server-daemon/current` 經由 `/opt/codex/packages/standalone/current` 解析之目標 SHALL 自動對應新版映像檔套件
- **AND** 新容器中新建的 CLI 與 daemon SHALL 皆以新版本執行而無需手動清理 volume

### Requirement: 啟動期對齊具備全路徑信任檢核與明確降級邊界

啟動期對齊流程 MUST 從 `/` 逐元件以不跟隨符號連結方式驗證 `$CODEX_HOME` 全路徑與子目錄之擁有權及寫入權限，並在協作環境下透過 Linux `O_CREAT | O_EXCL` 與 `O_PATH` + `/proc/self/fd` 無副作用驗證正規鎖檔、權限與穩定 inode 後拒絕覆寫非符號連結 `current`；符合信任規則且已對齊之目錄 SHALL 靜默成功，遇不信任路徑、異主、未對齊唯讀、非符號連結 `current`、鎖異常／逾時或需重開既有鎖檔時 `/proc/self/fd` 不可用 SHALL 印警告並跳過。

#### Scenario: 拒絕不受信任的祖先目錄、中間 symlink、異主目錄與非符號連結 current

- **WHEN** `$CODEX_HOME` 為相對路徑、含 `..`、任一祖先目錄為符號連結或非可信權限（如 `root:shared 0775` 之 group-writable 目錄、非 root sticky 目錄或非 sticky world-writable 目錄）、`$CODEX_HOME`（非 `common_init` 既有 `/root/.codex` 遷移連結）或其 `packages`/`app-server-daemon` 為符號連結、非當前 UID 擁有（含 `host-user` 切回 `root` 或唯讀異主 volume）或具 group/other 寫入權限，或 `current` 為一般檔案／實體目錄（無無視鎖之非協作外部寫入者同時替換）
- **THEN** 對齊流程 SHALL 拒絕修改且不跟隨任何不受信任符號連結觸及外部路徑，外部哨兵與既有 `current` SHALL 維持不變
- **AND** 入口 SHALL 印出明確警告至 stderr 並繼續完成容器啟動

#### Scenario: 鎖檔異常、鎖定逾時與 /proc/self/fd 不可用三狀態之精確行為

- **WHEN** `$CODEX_HOME` 路徑可信且可寫，分別處於：(a) `install.lock` 為 symlink、FIFO／特殊檔、硬連結（`st_nlink > 1`）、非當前 UID 擁有、無法收緊為 `0600` 或鎖定逾時，(b) `/proc/self/fd` 不可用但目錄已對齊，(c) `/proc/self/fd` 不可用且尚未有 `install.lock`，或 (d) `/proc/self/fd` 不可用且需重開既有未對齊目錄之 `install.lock`
- **THEN** 狀態 (b) SHALL 命中已對齊 fast path 靜默成功（零警告）；狀態 (c) SHALL 透過 `O_CREAT | O_EXCL` 新建 `0600` 鎖檔並成功完成對齊（不依賴 `/proc/self/fd`）；狀態 (a) 與 (d) SHALL 在不阻塞且無特殊檔 `open` 副作用的前提下印出警告至 stderr 並安全跳過改寫 `current`（既有 `current` 維持原指向，系統層 `/etc/codex/requirements.toml` 仍阻止任何 daemon 更新）
- **AND** 當既有 `install.lock` 為當前 UID 擁有之單連結正規檔且 `/proc/self/fd` 可用但權限較寬鬆（如 `0644`/`0666`），對齊流程 SHALL 透過已驗證 FD 收緊為 `0600` 並繼續完成鎖定與對齊

#### Scenario: 符合信任規則之唯讀已對齊 fast path 與唯讀未對齊降級之可預期行為

- **WHEN** `$CODEX_HOME`（或 `packages/app-server-daemon`）以不可寫或唯讀掛載方式存取（且 `$HOME` 其餘必要目錄可寫）並執行容器入口
- **THEN** 若目錄符合信任規則（包含由當前 UID 擁有）且 `current` 已是無異狀並指向 `/opt/codex/packages/standalone/current` 的符號連結，對齊流程 SHALL 命中唯讀 fast path 靜默成功且不建立鎖檔、不做任何寫入、不印警告
- **AND** 若 `current` 尚未對齊，對齊流程 SHALL 印出警告至 stderr 並跳過寫入而不使入口中止（既有 `current` 維持原指向，且 `/etc/codex/requirements.toml` 仍阻止任何更新）

#### Scenario: 繞過容器入口時仍受系統層策略保護並僅使用映像檔 CLI 來源

- **WHEN** 容器以 `--entrypoint /bin/bash` 繞過容器入口，並以全新自訂 `CODEX_HOME` 執行 `codex app-server daemon start`
- **THEN** `/etc/codex/requirements.toml` SHALL 仍阻止網路下載與 `pid-update-loop` 並拒絕 `codex app-server daemon update`
- **AND** daemon SHALL 由映像檔內建 CLI 套件複製啟動（版本仍等於 `CODEX_RELEASE`，但會於該自訂 `CODEX_HOME/packages/app-server-daemon/releases/` 產生本地副本，直到經由容器入口對齊）

### Requirement: 關閉 INSTALL_CODEX 或 INSTALL_RTK 時完全省略對應產物

當 `INSTALL_CODEX=false` 時，容器映像檔 MUST NOT 包含 `/etc/codex`、`/opt/codex` 或 `/usr/local/bin/codex`（含懸空符號連結），且容器入口（含 `root` 與 `host-user` 模式）SHALL 略過 Codex 對齊且不建立空的 `/opt/codex` 或 `$CODEX_HOME/packages/app-server-daemon/current`；當 `INSTALL_RTK=false` 時，映像檔 MUST NOT 包含 `/opt/rtk` 或 `/usr/local/bin/rtk`，且入口 SHALL 無警告略過 RTK 模板同步並正常完成其餘 HOME 連結與指令檔初始化。

#### Scenario: INSTALL_CODEX=false 與 INSTALL_RTK=false 建置與啟動皆不含殘留

- **WHEN** 分別以 (a) `INSTALL_CODEX=false` 或 (b) `INSTALL_CODEX=true, INSTALL_RTK=false` 建置映像檔，並以 `root` 與 `CODING_AGENT_AS_HOST_USER=true` 啟動容器入口
- **THEN** 在 (a) 下 `/etc/codex`、`/opt/codex` 與 `/usr/local/bin/codex` SHALL 皆不存在（既非實體亦非懸空 symlink），且不建立 `$CODEX_HOME/packages/app-server-daemon/current`
- **AND** 在 (b) 下 `/opt/rtk` 與 `/usr/local/bin/rtk` SHALL 皆不存在，`/etc/codex/requirements.toml`、Codex daemon 鎖定與純 HOME 連結／指令檔初始化 SHALL 正常運作，且入口 SHALL 無警告略過 RTK 模板同步

### Requirement: Smoke test 與整合測試驗證 Codex 版本鎖定、防竄改與裁剪

映像檔 smoke test（`scripts/smoke-test.sh`）與宿主側整合驗證 SHALL 依據與受測映像檔一致的 `CODEX_RELEASE`、`INSTALL_CODEX` 與 `INSTALL_RTK` 設定，驗證系統層策略、`/opt/*`、`herdr-core` 與 `/workspaces` 前置 `mnt_id` 與掛載邊界防禦、缺失 `/home/<name>` 建立、`GIT_CONFIG_GLOBAL` 四態與 XDG Git config 行為、非 root 異主原檔保留、建置期 RTK 模板可重現性與無破壞性有界同步、`/proc/self/fd` 三狀態、跨 UID 兩階段恢復、真實 `:ro` 掛載、daemon 版本一致與功能裁剪。

#### Scenario: 預設建置通過 Codex runtime 完整驗證

- **WHEN** 以預設設定與對應 `CODEX_RELEASE` 執行 `scripts/smoke-test.sh` 與宿主側整合驗證
- **THEN** 測試 SHALL 驗證 `codex --version` 符合 `CODEX_RELEASE`、`/etc/codex/requirements.toml` 與 `/opt/rtk`（`config.toml` 含 `enabled = false` 與固定 `consent_date`、`filters.toml`、`templates/` 重複生成一致且不含暫存路徑與無 `history.db` 洩漏）權限、`daemon_updates = false`、`prepare_host_user` 對 `/opt` 缺失根於 `fdinfo` 不可用時零寫入、對受管 `/opt/nvim-*` 與非掛載白名單 `/opt/*` 根之掛載邊界與重開可用 FD 權限修復、`prepare_herdr_core_state` 允許官方 `herdr-core` 獨立掛載與 `hc server` 就緒並拒絕其內部巢狀目錄／單檔 bind mount 與 `fdinfo` 故障零改動、對 `/workspaces/<name>` 原屬 root 工作區可寫性及拒絕 symlink／硬連結／巢狀子掛載、全新不存在 `/home/coding-agent` 與既有 `host-user` 之功能回歸、root 與非 root `GIT_CONFIG_GLOBAL` 四態與有／無 `$HOME/.gitconfig` 搭配 `$XDG_CONFIG_HOME/git/config` 之實際 `git config --global` 讀寫、非 root 異主既有檔保留與 supplementary group／setgid GID 保留、全流程巢狀・單檔 bind mount 與 `fdinfo` 故障注入零寫入降級、純連結槽位與可追加正規指令檔之原子替換、建置期 RTK 模板無破壞性有界同步（既有自訂靜態檔完整保留、同內容靜默略過、`renameat2(RENAME_NOREPLACE)` 全程 `st_nlink == 1`、三 agent 嚴格巢狀 `PreToolUse` schema、超過 `1 MiB` 增長中檔案與 `st_size` 不符讀取上限、預設與自訂／唯讀 `XDG_CONFIG_HOME` 及 `RTK_TELEMETRY_DISABLED=0` 之實際生效值、真實 launcher 就緒與零 zombie、顯式目標 UID/GID 舊版 symlink 原子遷移、`rtk hook codex`/`claude`/`copilot`/`opencode` 執行與 `opencode/rtk.ts` 語法・安裝路徑檢查，以及 `root`/`host-user` 下 `history.db` 內容保留與正常讀寫）
- **AND** 測試 SHALL 驗證對齊保留模擬 `releases/` 與 `config.toml`、拒絕不受信任祖先／子目錄／異主／非 symlink `current`／FIFO 與硬連結鎖檔、收緊 `0666` 鎖檔、驗證 `/proc/self/fd` 不可用三狀態、驗證 `install.lock` 阻擋真實 Codex 0.174.0 與外部持鎖同 inode 之逾時降級、驗證 `root → host-user → root` 與兩階段停機恢復（含硬連結與單檔 bind mount 鎖檔中止零改動）、驗證宿主側 `:ro` named volume、啟動 daemon 後三項版本皆等於 `CODEX_RELEASE`、無 `pid-update-loop`、無新增 `releases/` 且 `daemon update` 被拒絕，並於結束前停止測試 daemon

#### Scenario: 關閉 INSTALL_CODEX 或 INSTALL_RTK 時 smoke test 驗證無殘留產物

- **WHEN** 對 `INSTALL_CODEX=false` 或 `INSTALL_CODEX=true, INSTALL_RTK=false` 建置之映像檔以匹配環境變數執行 `scripts/smoke-test.sh`
- **THEN** 測試 SHALL 以 `-e` 與 `-L` 確認關閉功能之所有對應產物（`/etc/codex`、`/opt/codex`、`/usr/local/bin/codex` 或 `/opt/rtk`、`/usr/local/bin/rtk`）皆不存在，且啟用中的功能正常運作
