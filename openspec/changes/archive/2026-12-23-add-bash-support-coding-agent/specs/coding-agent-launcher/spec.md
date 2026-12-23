# Spec Delta

## MODIFIED Requirements

### Requirement: 啟動參數與使用者介面保持相容

`coding-agent()` 的外部參數介面與既有選項 SHALL 保持不變；改為背景 daemon 模式供 `hc-tui` / `herdr-app` 透過 `--via` 接入 MUST NOT 改變既有參數解析、使用者掛載或容器命名規則。Bash 與 zsh 兩個實作 SHALL 提供完全等價的參數介面、錯誤訊息與容器啟動行為；等價性以 mock docker/hc 攔截的 argv 與使用者可見輸出為準，`--via` quoting 只要能被 `sh -c` 正確還原即視為等價。

#### Scenario: 既有選項不受影響

- **WHEN** 使用者使用 `--network`、`--host-network`、`--rw-volume`、`--ro-volume`、`--no-default-workspace` 等既有選項
- **THEN** 各選項的解析與錯誤訊息 SHALL 與目前行為一致
- **AND** `common_run_args`、`workspace_mounts`、`agent_home_volumes` 的組合結果 SHALL 使用 `--entrypoint /usr/local/bin/herdr-remote-entrypoint`、`--init`、`CODING_AGENT_ZOMBIE_FIX=1`、XDG/HC 環境變數與 `/opt/nvim-state/herdr-core` 容器隔離 tmpfs 掛載

#### Scenario: 背景 daemon 啟動與 --via 接入

- **WHEN** 使用者執行 `coding-agent`
- **THEN** 函式 SHALL 在背景啟動容器、等待 `hc server status --json` 就緒後立即返回宿主 shell（不佔用前景 TTY）
- **AND** 輸出之 `hc machine add --name <alias> --via 'docker exec -i ... sh -c'` SHALL 可直接讓 `hc` / `hc-tui` / `herdr-app` 接入容器內核心

#### Scenario: Bash 與 zsh 行為一致

- **WHEN** 同一參數組合分別在 bash（`source scripts/coding-agent.bash`）與 zsh（`source scripts/coding-agent.zsh`）下執行，且 `docker`、`hc`、`sleep`、`date` 被替換為記錄 argv 並回傳固定值的 mock（`docker inspect` 回 Running=true、`docker exec hc server status` 回含 pid/version 的 JSON、`docker network connect` 成功）
- **THEN** 兩者產生的 `docker run` 參數、容器名稱規則、工作區掛載 SHALL 完全一致
- **AND** 錯誤訊息（未知選項、重複 workspace 名稱、互斥參數等）SHALL 在兩種 shell 下文字一致

## ADDED Requirements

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
