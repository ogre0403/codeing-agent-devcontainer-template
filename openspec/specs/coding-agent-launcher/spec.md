# coding-agent-launcher Specification

## Purpose

定義 `coding-agent()` 作為 host 端容器啟動器的行為契約，確保以 `--init` 啟動容器時能正確回收背景子進程、避免 zombie，且不改變既有參數介面與工作區掛載行為。

## Requirements

### Requirement: 容器啟動必須防止 zombie 殘留

`coding-agent()` 啟動的背景 daemon 容器（`--rm --init -d` + `herdr-remote-entrypoint`）SHALL NOT 在 `hc server` 就緒後於容器內留下 `<defunct>` zombie process；所有由 entrypoint 背景任務（例如 `initialize_rtk`）產生的子進程 MUST 透過 daemon 化使 supervisor `sh`（`setsid sh -c 'rtk ...'`）的父進程為 PID 1 的 `tini`，且中間進程 SHALL 由 entrypoint shell 同步回收，不殘留於前景監控進程；supervisor SHALL 負責等待其 `rtk` 子進程並最終由 `tini` 回收。

#### Scenario: 單一網路啟動無 zombie

- **WHEN** 使用者執行 `coding-agent`（無額外 `--network` 或單一 `--network`）
- **THEN** 容器 SHALL 以 `--rm --init -d` 背景 daemon 模式啟動 `herdr-remote-entrypoint`（無前景互動 shell），且 `initialize_rtk` 的 supervisor `sh` SHALL 以 daemon 化方式啟動，使其 PPID 為 1
- **AND** 容器就緒後 SHALL 輸出可直接供 `hc` / `hc-tui` / `herdr-app` 接入的 `hc machine add --name <alias> --via 'docker exec -i ... sh -c'` 指令，且容器內 `ps -o stat,cmd` SHALL NOT 顯示 `Z` 狀態

#### Scenario: 多網路啟動無 zombie

- **WHEN** 使用者執行 `coding-agent --network net1 --network net2`（其中 `net1`、`net2` 為已存在的 Docker network）
- **THEN** 初始 `docker run --rm --init -d` 階段 SHALL 包含 `--init`
- **AND** 後續 `docker network connect` 與 `hc server` 就緒探測及 `--via` 連線輸出 SHALL 正常完成（不執行 `docker attach`）
- **AND** 容器就緒後 `ps -o stat,cmd` 仍 SHALL NOT 出現 `Z` 狀態

#### Scenario: 背景初始化不阻塞啟動且不殘留

- **WHEN** `agent/lib/common.sh` 的 `initialize_rtk` 以 daemon 化背景方式執行
- **THEN** 該 supervisor `sh` 結束後 SHALL 被 PID 1 的 `tini` 回收，且 supervisor 會等待其 `rtk` 子進程完成
- **AND** 常駐 `hc server` 的啟動時間與 `--via` 接入行為 SHALL 不被阻塞
- **AND** 僅當 `CODING_AGENT_ZOMBIE_FIX=1` 時啟用此 daemon 化，其他 entrypoint（例如 `nvim`）仍沿用原有行為

### Requirement: 啟動參數與使用者介面保持相容

`coding-agent()` 的外部參數介面與既有選項 SHALL 保持不變；改為背景 daemon 模式供 `hc-tui` / `herdr-app` 透過 `--via` 接入 MUST NOT 改變既有參數解析、使用者掛載或容器命名規則。

#### Scenario: 既有選項不受影響

- **WHEN** 使用者使用 `--network`、`--host-network`、`--rw-volume`、`--ro-volume`、`--no-default-workspace` 等既有選項
- **THEN** 各選項的解析與錯誤訊息 SHALL 與目前行為一致
- **AND** `common_run_args`、`workspace_mounts`、`agent_home_volumes` 的組合結果 SHALL 使用 `--entrypoint /usr/local/bin/herdr-remote-entrypoint`、`--init`、`CODING_AGENT_ZOMBIE_FIX=1`、XDG/HC 環境變數與 `/opt/nvim-state/herdr-core` 容器隔離 tmpfs 掛載

#### Scenario: 背景 daemon 啟動與 --via 接入

- **WHEN** 使用者執行 `coding-agent`
- **THEN** 函式 SHALL 在背景啟動容器、等待 `hc server status --json` 就緒後立即返回宿主 shell（不佔用前景 TTY）
- **AND** 輸出之 `hc machine add --name <alias> --via 'docker exec -i ... sh -c'` SHALL 可直接讓 `hc` / `hc-tui` / `herdr-app` 接入容器內核心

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
