# coding-agent-launcher Specification

## Purpose

定義 `coding-agent()` 作為 host 端容器啟動器的行為契約，確保以 `--init` 啟動容器時能正確回收背景子進程、避免 zombie，且不改變既有參數介面與工作區掛載行為。

## Requirements

### Requirement: 容器啟動必須防止 zombie 殘留

`coding-agent()` 啟動的容器 SHALL NOT 在 `herdr` 啟動完成後於容器內留下 `<defunct>` zombie process；所有由 entrypoint 背景任務（例如 `initialize_rtk`）產生的子進程 MUST 透過 daemon 化使 supervisor `sh`（`setsid sh -c 'rtk ...'`）的父進程為 PID 1 的 `tini`，且中間進程 SHALL 由 entrypoint shell 同步回收，不殘留於 `herdr`；supervisor SHALL 負責等待其 `rtk` 子進程並最終由 `tini` 回收。

#### Scenario: 單一網路啟動無 zombie

- **WHEN** 使用者執行 `coding-agent`（無額外 `--network` 或單一 `--network`）
- **THEN** 容器 SHALL 以 `--init` 啟動，且 `initialize_rtk` 的 supervisor `sh` SHALL 以 daemon 化方式啟動，使其 PPID 為 1
- **AND** 容器內 `ps -o stat,cmd` SHALL NOT 顯示 `Z` 狀態的 `[herdr-entrypoin]` 或 `[bash]`

#### Scenario: 多網路啟動無 zombie

- **WHEN** 使用者執行 `coding-agent --network net1 --network net2`（其中 `net1`、`net2` 為已存在的 Docker network）
- **THEN** 初始 `docker run --rm -dit` 階段 SHALL 包含 `--init`
- **AND** 後續 `docker network connect` 與 `docker attach` 流程 SHALL 保持原有行為
- **AND** 容器就緒後 `ps -o stat,cmd` 仍 SHALL NOT 出現 `Z` 狀態

#### Scenario: 背景初始化不阻塞啟動且不殘留

- **WHEN** `agent/lib/common.sh` 的 `initialize_rtk` 以 daemon 化背景方式執行
- **THEN** 該 supervisor `sh` 結束後 SHALL 被 PID 1 的 `tini` 回收，而非由 `herdr` 持有，且 supervisor 會等待其 `rtk` 子進程完成
- **AND** `herdr` 的啟動時間與前景互動行為 SHALL 與啟用前一致
- **AND** 僅當 `CODING_AGENT_ZOMBIE_FIX=1` 時啟用此 daemon 化，其他 entrypoint（例如 `nvim`）仍沿用原有行為

### Requirement: 啟動參數與使用者介面保持相容

`coding-agent()` 的外部介面與既有選項 SHALL 保持不變；加入 `--init` MUST NOT 改變參數解析、volume 掛載、TTY 行為或容器命名規則。

#### Scenario: 既有選項不受影響

- **WHEN** 使用者使用 `--network`、`--host-network`、`--rw-volume`、`--ro-volume`、`--no-default-workspace` 等既有選項
- **THEN** 各選項的解析與錯誤訊息 SHALL 與目前行為一致
- **AND** `common_run_args`、`workspace_mounts`、`agent_home_volumes` 的組合結果 SHALL 除 `--init` 與內部 `CODING_AGENT_ZOMBIE_FIX` 環境變數外保持不變

#### Scenario: TTY 與 attach 行為不變

- **WHEN** 容器以 `docker run --rm -it` 或 `docker run --rm -dit` + `docker attach` 啟動
- **THEN** `herdr` 的 TTY 尺寸等待邏輯與互動輸入 SHALL 正常運作
- **AND** `docker attach` 的 detach（例如 `Ctrl-p Ctrl-q`）SHALL 僅分離會話而不終止容器，除非主進程本身退出

### Requirement: 訊號轉發與容器生命週期正確

以 `--init` 啟動的容器 SHALL 正確轉發 `SIGTERM`/`SIGINT` 至前台主進程，並在 `docker stop` 或主進程正常退出時完整清理。

#### Scenario: 正常退出清理

- **WHEN** `herdr` 主進程正常退出（使用者在 `herdr` 中退出）
- **THEN** 容器 SHALL 依 `--rm` 自動移除
- **AND** `docker ps -a` 中 SHALL NOT 殘留對應的 container

#### Scenario: 訊號終止

- **WHEN** 對容器執行 `docker stop`（發送 `SIGTERM`）
- **THEN** `tini` 作為 PID 1 SHALL 轉發訊號至 `herdr` 主進程
- **AND** 容器 SHALL 在逾時內正常退出，無需強制 `SIGKILL`

#### Scenario: 訊號中斷

- **WHEN** 對容器執行 `docker kill -s SIGINT`（發送 `SIGINT`）
- **THEN** `tini` SHALL 轉發 `SIGINT` 至 `herdr` 主進程
- **AND** 容器 SHALL 依 `herdr` 對 `SIGINT` 的處理正常回應或退出

#### Scenario: 強制終止

- **WHEN** 對容器執行 `docker rm -f`（發送 `SIGKILL`）
- **THEN** 容器 SHALL 被強制移除
- **AND** 不依賴 `tini` 的訊號轉發路徑

