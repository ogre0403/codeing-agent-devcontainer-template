# coding-agent-launcher Specification

## Purpose

定義 `coding-agent()` 作為 host 端容器啟動器的行為契約，確保以 `--init` 啟動容器時能正確回收背景子進程、避免 zombie，且不改變既有參數介面與工作區掛載行為。

## Requirements

### Requirement: 容器啟動必須防止 zombie 殘留

`coding-agent()` 啟動的背景 daemon 容器（`--rm --init -d` + `herdr-remote-entrypoint`）SHALL NOT 在 `hc server` 就緒後於容器內留下 `<defunct>` zombie process；`agent/lib/common.sh` 的 `initialize_rtk` MUST 改採無背景子行程模式——當 `INSTALL_RTK=true`（`/opt/rtk/templates` 存在）時執行具單檔 `1 MiB` 實際有界讀取上限（最多讀取 `1 MiB + 1 byte`）與可中斷操作 `5 秒` 預算之同步模板合併，當 `INSTALL_RTK=false` 時立即無警告略過（皆不啟動 `setsid sh -c 'rtk ...'` supervisor 或背景 `rtk` 子進程），維持 `--init` 與 `CODING_AGENT_ZOMBIE_FIX=1` 既有啟動參數相容性並消除殘留背景進程對管線 EOF 與 zombie 的影響。

#### Scenario: 單一網路啟動無 zombie

- **WHEN** 使用者執行 `coding-agent`（無額外 `--network` 或單一 `--network`）
- **THEN** 容器 SHALL 以 `--rm --init -d` 背景 daemon 模式啟動 `herdr-remote-entrypoint`（無前景互動 shell），且 `initialize_rtk` SHALL 於入口內完成同步模板合併或（`INSTALL_RTK=false` 時）無警告略過，不留下背景 supervisor `sh` 或 `rtk` 子進程
- **AND** 容器就緒後 SHALL 輸出可直接供 `hc` / `hc-tui` / `herdr-app` 接入的 `hc machine add --name <alias> --via 'docker exec -i ... sh -c'` 指令，且容器內 `ps -o stat,cmd` SHALL NOT 顯示 `Z` 狀態

#### Scenario: 多網路啟動無 zombie

- **WHEN** 使用者執行 `coding-agent --network net1 --network net2`（其中 `net1`、`net2` 為已存在的 Docker network）
- **THEN** 初始 `docker run --rm --init -d` 階段 SHALL 包含 `--init`
- **AND** 後續 `docker network connect` 與 `hc server` 就緒探測及 `--via` 連線輸出 SHALL 正常完成（不執行 `docker attach`）
- **AND** 容器就緒後 `ps -o stat,cmd` 仍 SHALL NOT 出現 `Z` 狀態

#### Scenario: 背景初始化不阻塞啟動且不殘留

- **WHEN** 任一容器入口（含 `herdr-remote-entrypoint`、`herdr-entrypoint`、`nvim-entrypoint` 與 `agent-entrypoint`，無論是否設定 `CODING_AGENT_ZOMBIE_FIX=1`，且涵蓋 `INSTALL_RTK=true` 與 `INSTALL_RTK=false`）執行 `common_init` 內的 `initialize_rtk`（包含超大／增長中檔案、可中斷逾時或 I/O 失敗之降級情境）
- **THEN** `INSTALL_RTK=false` 時 SHALL 立即無警告略過；`INSTALL_RTK=true` 時 SHALL 以每檔最多讀取 `1 MiB + 1 byte` 之實際有界讀取與可中斷操作 `5 秒` 預算完成同步模板合併或印警告降級返回（不啟動任何背景 supervisor `sh` 或背景 `rtk` 子進程，不殘留背景行程持有 stdout/stderr 管線或產生 zombie；核心態不可中斷 D-state I/O 屬 OS 層限制）
- **AND** `common_init` 完成後 `hc server` 就緒、呼叫端管線 EOF、`--via` 接入與 `docker stop` 優雅退出 SHALL 不受殘留背景行程阻塞


### Requirement: 啟動參數與使用者介面保持相容

`coding-agent()` 的外部參數介面與既有選項 SHALL 保持不變；改為背景 daemon 模式供 `hc-tui` / `herdr-app` 透過 `--via` 接入 MUST NOT 改變既有參數解析、使用者掛載或容器命名規則。Bash 與 zsh 兩個實作 SHALL 提供完全等價的參數介面、錯誤訊息與容器啟動行為；等價性以 mock docker/hc 攔截的 argv 與使用者可見輸出為準，`--via` quoting 只要能被 `sh -c` 正確還原即視為等價。

#### Scenario: 既有選項不受影響

- **WHEN** 使用者使用 `--network`、`--host-network`、`--rw-volume`、`--ro-volume`、`--no-default-workspace` 等既有選項
- **THEN** 各選項的解析與錯誤訊息 SHALL 與目前行為一致
- **AND** `common_run_args`、`workspace_mounts`、`agent_home_volumes` 的組合結果 SHALL 使用 `--entrypoint /usr/local/bin/herdr-remote-entrypoint`、`--init`、`CODING_AGENT_ZOMBIE_FIX=1`、XDG/HC 環境變數與 `/opt/nvim-state/herdr-core` 容器隔離 tmpfs 掛載

#### Scenario: 背景 daemon 啟動與 --via 接入

- **WHEN** 使用者執行 `coding-agent`
- **THEN** 函式 SHALL 在背景啟動容器，於有限時間內等候容器入口確認核心就緒後立即返回宿主 shell（不佔用前景 TTY）
- **AND** 輸出之 `hc machine add --name <alias> --via 'docker exec -i ... sh -c'` SHALL 可直接讓 `hc` / `hc-tui` / `herdr-app` 接入容器內核心

#### Scenario: Bash 與 zsh 行為一致

- **WHEN** 同一參數組合分別在 bash（`source scripts/coding-agent.bash`）與 zsh（`source scripts/coding-agent.zsh`）下執行，且 Docker 與計時相關命令由記錄 argv 的 mock 模擬
- **THEN** 兩者產生的 `docker run` 參數、容器名稱規則、工作區掛載 SHALL 完全一致
- **AND** 就緒等待、連線輸出與錯誤訊息（未知選項、重複 workspace 名稱、互斥參數等）SHALL 在兩種 shell 下行為一致

### Requirement: 就緒探測不得搶先啟動核心

`coding-agent` 容器的入口 SHALL 在初始化完成後負責啟動核心；宿主端的就緒探測 MUST NOT 啟動或重啟核心。核心啟動的程序 SHALL 繼承 Docker 已轉發的應用程式環境變數，保留非空值與空字串的差異。

#### Scenario: 容器初始化慢於首次探測

- **WHEN** 以 Bash 或 Zsh 啟動容器，且宿主端在核心啟動前已開始探測
- **THEN** 探測 SHALL 繼續等待，且 MUST NOT 建立核心或提早印出連線指令
- **AND** 入口完成啟動後，`hc exec` SHALL 能辨識既有轉發清單中的測試變數已設定，且其值分別為預期非空字串及空字串

#### Scenario: 就緒失敗或映像不相容

- **WHEN** 容器提早退出、核心未能在期限內就緒，或映像不提供所需的就緒訊號
- **THEN** 啟動器 SHALL 以非零狀態回傳，MUST NOT 印出成功連線指令，並盡力清理此次啟動的容器
- **AND** 未取得就緒訊號的診斷 SHALL 提示舊映像需要重建，且 MUST NOT 回退至可隱式啟動核心的探測


### Requirement: 訊號轉發與容器生命週期正確

以 `--rm --init -d` 啟動的背景 daemon 容器 SHALL 正確轉發 `SIGTERM`/`SIGINT` 至 `herdr-remote-entrypoint`，並在 `docker stop` 時優雅停止 `hc server` 且由 `--rm` 自動移除容器。

#### Scenario: 訊號終止與自動清理

- **WHEN** 對背景 daemon 容器執行 `docker stop`（發送 `SIGTERM`）
- **THEN** `tini` 作為 PID 1 SHALL 轉發訊號至 `herdr-remote-entrypoint` 觸發優雅 `hc server stop`
- **AND** 容器 SHALL 在逾時內正常退出並依 `--rm` 自動移除，`docker ps -a` 中 SHALL NOT 殘留對應的 container

#### Scenario: 訊號中斷

- **WHEN** 對背景 daemon 容器執行 `docker kill -s SIGINT`（發送 `SIGINT`）
- **THEN** `tini` SHALL 轉發 `SIGINT` 至 `herdr-remote-entrypoint` 觸發優雅 `hc server stop` 並正常退出移除

#### Scenario: 強制終止

- **WHEN** 對容器執行 `docker rm -f`（發送 `SIGKILL`）
- **THEN** 容器 SHALL 被強制移除
- **AND** 不依賴 `tini` 的訊號轉發路徑

### Requirement: Bash 實作必須與 zsh 行為等價且符合 Bash 語法

系統 SHALL 提供 `scripts/coding-agent.bash`，其在 bash 3.2+ 下可被 `source` 且 SHALL NOT 使用任何 zsh 專有語法；所有原有 zsh 語法 MUST 以 bash 等價寫法替換，包含路徑處理、大小寫轉換、陣列索引與字串轉義；一律使用 `tr` 進行大小寫轉換，不依賴 bash 4+ 的 `${var,,}`。

#### Scenario: Bash 載入無錯誤

- **WHEN** 使用者在 bash 執行 `bash -n scripts/coding-agent.bash` 與 `bash -c 'source scripts/coding-agent.bash; type coding-agent'`
- **THEN** 兩者 SHALL 皆成功且無語法錯誤或 `command not found: print` 等 zsh 殘留

#### Scenario: 路徑與名稱推導等價

- **WHEN** `coding-agent` 在 bash 下推導 `dir_name`、`container_name`、`machine_name`、`host_path` 與 `workspace_name`
- **THEN** 其結果 SHALL 與 zsh 版在相同 `$PWD` 與參數下產生的值一致
- **AND** 需符合現有命名規則（machine name 符合 `^[a-z0-9][a-z0-9_-]{0,31}$` 且非 `^t[0-9]+$`）

#### Scenario: Bash 無 zsh 專有符號殘留

- **WHEN** 檢查 `scripts/coding-agent.bash` 內容
- **THEN** SHALL NOT 包含 `${PWD:t}`、`:l`、`:A`、`${(q)}`、`${(qq)}`、`${var[1,32]}`、`print -u2` 等 zsh 專有語法
- **AND** SHALL 使用 bash 等價（`basename`/`##*/`、`tr`、`realpath`/`readlink -f`/`cd+pwd`、`printf '%q'`、`printf >&2`、`${var:0:32}` 等）

### Requirement: 安裝腳本自動判斷 shell 並採用對應 alias script

`scripts/install-coding-agent.sh` SHALL 自動判斷「將載入 rc 檔的互動式 shell」為 bash 或 zsh，並據此選擇對應的 alias script 與預設 rc 檔案；同時 SHALL 支援顯式參數與環境變數覆蓋自動判斷，且保持向後相容；當無法可靠判斷時 SHALL 以非零退出並提示使用者指定 `--shell`，不得靜默寫入錯誤檔案。

#### Scenario: 自動判斷並安裝至對應 rc

- **WHEN** 使用者在 bash 父進程環境下執行 `scripts/install-coding-agent.sh --shell auto` 或無參數且父進程鏈可識別為 bash
- **THEN** 腳本 SHALL 判定為 bash，預設 `target` 為 `$HOME/.bashrc`，並注入 `scripts/coding-agent.bash` 與 `scripts/devcontainer-aliases.bash`
- **WHEN** 使用者在 zsh 父進程環境下執行同一指令且父進程鏈可識別為 zsh
- **THEN** 腳本 SHALL 判定為 zsh，預設 `target` 為 `${ZDOTDIR:-$HOME}/.zshrc`，並注入 `scripts/coding-agent.zsh` 與 `scripts/devcontainer-aliases.zsh`

#### Scenario: 父進程優先於登入 shell

- **WHEN** 父進程鏈可識別為 bash 但 `$SHELL` 為 zsh（反之亦然）
- **THEN** 腳本 SHALL 以父進程鏈結果為準，判定為 bash（或 zsh）
- **AND** 不因 `$SHELL` 衝突而報錯

#### Scenario: 父進程鏈多 shell 時取最近者

- **WHEN** 從 zsh 啟動 bash 再執行 installer，父進程鏈向上追溯同時包含 zsh 與 bash 祖先
- **THEN** 腳本 SHALL 以距離 installer 最近的可識別 shell 為準（例如 PPID 為 bash 即判定為 bash）

#### Scenario: 環境變數覆蓋

- **WHEN** 設置 `CODING_AGENT_SHELL=bash` 或 `zsh` 後執行無參數安裝
- **THEN** 腳本 SHALL 直接採用該值對應的 target 與內容，忽略自動偵測
- **WHEN** 同時設置 `CODING_AGENT_SHELL=bash` 與 `--shell auto`
- **THEN** `--shell auto` SHALL 觸發自動偵測，忽略環境變數（`--shell` 優先於環境變數）
- **WHEN** 同時設置 `CODING_AGENT_SHELL=bash` 與 `--shell zsh`
- **THEN** `--shell zsh` SHALL 優先，安裝為 zsh 版
- **WHEN** `CODING_AGENT_SHELL` 為非法值（非 bash/zsh，含 `auto`）
- **THEN** 腳本 SHALL 報錯並以非零退出，不修改任何檔案

#### Scenario: 無法判斷時報錯

- **WHEN** 自動偵測無法取得可信結果（父進程鏈與 `$SHELL` 皆無結論）
- **THEN** 腳本 SHALL 輸出 `Unable to detect shell. Please specify --shell bash|zsh` 至 stderr 並以非零狀態碼退出
- **AND** SHALL NOT 修改任何 rc 檔案

#### Scenario: --file 與 --shell 正交

- **WHEN** 使用者執行 `scripts/install-coding-agent.sh --file /tmp/custom-rc --shell bash`
- **THEN** 腳本 SHALL 寫入 `/tmp/custom-rc` 且內容為 bash 版
- **WHEN** 使用者僅執行 `--file /tmp/custom-rc` 但無法自動判斷 shell
- **THEN** 腳本 SHALL 報錯要求補 `--shell`，不以檔案路徑名稱推斷 shell
- **WHEN** 使用者執行 `--shell auto --file /tmp/custom-rc` 且自動偵測成功為 zsh
- **THEN** 腳本 SHALL 寫入 `/tmp/custom-rc` 且內容為 zsh 版

#### Scenario: 向後相容與標記區塊

- **WHEN** 目標 rc 檔已存在舊的 `# >>> codeing-agent-devcontainer: coding-agent >>>` 區塊（無論先前為 bash 或 zsh 內容）
- **THEN** 腳本 SHALL 移除所有舊區塊後再寫入新區塊，確保同一檔案內僅保留單一區塊，避免重複或跨 shell 污染
- **WHEN** 使用者先裝 zsh 版後改裝 bash 版至同一檔案
- **THEN** 舊 zsh 區塊 SHALL 被覆蓋為 bash 區塊，不殘留兩份
- **AND** 最終輸出提示 SHALL 明確顯示實際安裝的 shell 類型與目標檔案路徑（例如 `Installed coding-agent() [bash] in /home/user/.bashrc`）

#### Scenario: 安裝後可在目標 shell 載入

- **WHEN** 安裝完成後，僅抽取 marker 區塊內內容至暫存檔（避免執行 rc 中其他使用者設定），並以對應 shell 執行 `bash -n <extracted>`/`bash -c 'source <extracted>; type coding-agent; type devcontainer'` 或 `zsh -n`/`zsh -c 'source <extracted>; ...'`
- **THEN** SHALL 無語法錯誤且 `type coding-agent` 與 `type devcontainer` 皆成功
- **AND** 重複安裝同一 shell 至同一檔案 SHALL NOT 產生重複 marker 區塊

#### Scenario: 錯誤處理

- **WHEN** 使用者傳入未知選項或 `--shell` 非 `bash`/`zsh`/`auto` 或 `--file` 缺少參數
- **THEN** 腳本 SHALL 輸出使用說明至 stderr 並以非零狀態碼退出
- **AND** SHALL NOT 修改任何 rc 檔案

#### Scenario: Help 成功退出

- **WHEN** 使用者執行 `scripts/install-coding-agent.sh --help` 或 `-h`
- **THEN** 腳本 SHALL 輸出使用說明至 stdout 並以 0 退出
- **AND** SHALL NOT 修改任何 rc 檔案

### Requirement: Devcontainer aliases 雙 shell 支援

系統 SHALL 提供 `scripts/devcontainer-aliases.bash` 與 `scripts/devcontainer-aliases.zsh`，兩者 SHALL 在各自 shell 下可被 `source` 且提供等價的 `devcontainer` 函式與 alias 行為；驗證以實際載入與 mock docker argv 為準。

#### Scenario: 雙 shell 載入等價

- **WHEN** 分別在 bash 下 `bash -c 'source scripts/devcontainer-aliases.bash; type devcontainer; alias devcontainer-stop'` 與 zsh 下 `zsh -c 'source scripts/devcontainer-aliases.zsh; type devcontainer'`
- **THEN** 兩者 SHALL 皆成功且 `devcontainer` 函式定義一致
- **AND** 以 mock `docker` 執行 `devcontainer` 後記錄的 argv SHALL 在兩 shell 下一致

#### Scenario: 語法檢查

- **WHEN** 執行 `bash -n scripts/devcontainer-aliases.bash` 與 `zsh -n scripts/devcontainer-aliases.zsh`
- **THEN** 兩者 SHALL 皆無語法錯誤
