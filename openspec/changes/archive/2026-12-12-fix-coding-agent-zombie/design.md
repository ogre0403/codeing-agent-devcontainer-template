# Design

## Context

現狀：`scripts/coding-agent.zsh` 提供 `coding-agent()`，依網路參數選擇兩條 `docker run` 路徑（單網路 `docker run --rm -it` 直連，`docker attach`；多網路 `docker run --rm -dit` + `docker network connect` + `docker attach`）。容器 entrypoint 為 `agent/herdr-entrypoint.sh`，其 `common_init` 會在 `initialize_rtk()` 中以 `( gos ... ) & disown` 背景化執行 `rtk telemetry disable` / `rtk init` 等初始化，隨後 `exec herdr` 將 shell 替換為 `herdr` 主進程。

約束：
- 僅改 `coding-agent` 相關啟動路徑（`scripts/coding-agent.zsh` 與其容器內的 `initialize_rtk` 背景任務），不改 `herdr` 本體邏輯與 `exec` 行為。
- 保持所有 `coding-agent()` 選項（`--network`、`--host-network`、`--rw-volume`、`--ro-volume`、`--no-default-workspace`）與 `common_run_args`、`workspace_mounts` 組合不變。
- 容器 PID 1 必須具備 `SIGCHLD` 回收能力，但 `tini` 僅回收被重指派至 PID 1 的孤兒；若背景任務仍為 `herdr` 的直接子進程，`tini` 無法代為 `waitpid`。因此需同時滿足：(1) `--init` 提供孤兒回收，(2) 背景任務經 daemon 化使父進程為 PID 1。
- 經 p5 codex 二次 review 指正：單加 `--init` 不足以回收 `herdr` 的直接子進程，必須配套 daemon 化。

## Goals / Non-Goals

**Goals:**
- 消除 `coding-agent` 啟動容器內的 zombie（`ps -o stat,cmd` 無 `Z` 狀態），同時保持 `herdr` 啟動不被阻塞。
- 兩條啟動路徑（單網路直連、多網路 detached+attach）行為與訊號轉發保持現狀。
- 變更最小化：僅調整 `scripts/coding-agent.zsh` 的 `docker run` 基礎參數與 `agent/lib/common.sh` 的 `initialize_rtk` daemon 化方式。

**Non-Goals:**
- 不將 `initialize_rtk` 改為同步（會阻塞啟動 1–3 秒）。
- 不改 `scripts/herdr-machine.sh` / `agent/herdr-remote-entrypoint.sh` 的 remote 啟動路徑（另案處理）。
- 不新增設定檔或 image 內建 `tini` binary（依賴 Docker `--init` 注入）；僅新增單一內部環境變數 `CODING_AGENT_ZOMBIE_FIX` 用於條件化 daemon 化。

## Decisions

### 決策 1：在 `coding-agent.zsh` 的兩處 `docker run` 加入 `--init`，並將 `initialize_rtk` 改為正確的 daemon 化

- **內容**：
  - `docker_run_args` 改為 `docker run --rm --init -dit`，`attached_run_args` 改為 `docker run --rm --init -it`，位於基礎參數位置，避免與 `common_run_args` 順序依賴，並經 `common_run_args` 注入 `CODING_AGENT_ZOMBIE_FIX=1`。
  - `agent/lib/common.sh` 的 `initialize_rtk()` 由 `( ... ) & disown` 改為條件化 daemon 化：當 `CODING_AGENT_ZOMBIE_FIX=1` 時，以前景 subshell 執行 `( setsid sh -c 'rtk ...' < /dev/null > /dev/null 2>&1 & )`，該中間 shell 僅做 `setsid` 後立即退出，父 entrypoint shell 同步回收中間進程，使 supervisor `sh`（`setsid sh -c 'rtk ...'`）被 reparent 至 `tini(1)`。supervisor 自身會等待其 `rtk` 子進程，結束後由 `tini` 回收 supervisor。進程樹：`tini(1)` → `herdr-entrypoint.sh(S)` → `S1(中間 shell)` → `supervisor(setsid sh)`；S 等待 S1 結束後 `exec herdr`，`herdr` 與 supervisor 為兄弟（皆 PPID=1），無 zombie 殘留。
- **理由**：單加 `--init` 時 `herdr` 仍為背景任務的父進程，`tini` 不會替 `herdr` 回收其直接子進程（經 codex 二次 review 指正）。daemon 化使背景任務成為 `tini` 的直接子進程，`tini` 才能正確回收；中間進程由 entrypoint shell 同步回收，不殘留於 `herdr`；同時保持 `rtk` 本身背景化，不阻塞 `herdr` 啟動。
- **替代方案**：
  - 在 `herdr-entrypoint.sh` 加入 `trap 'wait' SIGCHLD` → 需在 `exec` 前持續處理，且 `herdr` 替換後 trap 消失，不徹底。
  - 在 `common.sh` 移除 `& disown` 改同步 → 阻塞啟動 1–3 秒，違背設計。
  - 在 image 內安裝 `tini` 並改 `ENTRYPOINT` → 需重建 image，效果與 `--init` 重疊但範圍更大。
- **驗證**：`docker inspect --format '{{.HostConfig.Init}}'` 為 `true`；容器內 `ps -o pid,ppid,cmd` 顯示 PID 1 為 `tini`/`docker-init`，存活期間 daemon 的 supervisor `sh`（`setsid sh -c 'rtk ...'`）PPID 為 1（與 `herdr` 為兄弟），該 supervisor 會等待並回收其 `rtk` 子進程，最終由 `tini` 回收 supervisor，`ps -o stat` 全程無 `Z`。

### 決策 2：保持 `docker attach` 與多網路連接流程不變

- **內容**：多網路路徑仍先 `docker run --rm -dit --init`，再 `docker network connect` 遍歷 `networks[2,-1]`，最後 `docker attach`；單網路路徑仍 `docker run --rm -it --init` 直連。
- **理由**：`--init` 不影響 detached/attached、TTY 分配或 `network connect` 時序；原有 `herdr` 對 `0x0` TTY 的等待邏輯仍生效。
- **替代方案**：統一為 `docker run --init` + `docker start --attach` → 改變既有錯誤處理（`docker logs` / `docker inspect` 判斷容器是否退出），風險高於收益。

### 決策 3：`agent/lib/common.sh` 的條件化 daemon 化與共用影響

- **內容**：`initialize_rtk` 兩個分支（host-user `gosu` 與一般）改為條件化：當 `CODING_AGENT_ZOMBIE_FIX=1` 時，以前景 `( setsid sh -c 'rtk ...' < /dev/null > /dev/null 2>&1 & )` 執行並由 entrypoint shell 同步回收中間進程，supervisor `sh`（`setsid sh -c 'rtk ...'`）PPID 變為 1 並等待其 `rtk` 子進程，結束後由 `tini` 回收；否則保留原有 `( ... ) & disown` 行為。`scripts/coding-agent.zsh` 經 `common_run_args` 注入該環境變數，僅 `coding-agent` 容器啟用新路徑。
- **理由**：`common.sh` 被四個 entrypoint（`entrypoint.sh`、`herdr-entrypoint.sh`、`nvim-entrypoint.sh`、`herdr-remote-entrypoint.sh`）共用；`scripts/nvim.zsh` 的容器無 `--init`，若無條件 daemon 化，其孤兒將被重指派至 `nvim`（PID 1 非 `tini`），仍無法保證回收且可能改變既有行為。條件化確保僅 `coding-agent`（有 `--init` 且注入變數）受益，其他路徑保持原狀且經驗證不影響 `nvim` 啟動；`herdr-remote-entrypoint.sh` 需另案同時補上 `--init` 與該環境變數才能完整受益。
- **驗證**：`coding-agent` 容器內 `env | grep CODING_AGENT_ZOMBIE_FIX` 為 `1` 且 PPID 為 1；`nvim` 容器內該變數為空且行為與改動前一致。

## Risks / Trade-offs

- **[Risk] 舊版 Docker 不支援 `--init`** → Mitigation：本專案基線為現代 Docker（皆支援 `--init`），不提供靜默回退；若 `docker run --init` 失敗應明確報錯而非退回無回收的舊行為。
- **[Risk] `tini` 信號轉發差異** → Mitigation：`tini` 預設轉發 `SIGTERM`/`SIGINT` 至子進程，`herdr` 為其子進程，行為與現狀一致；以 `docker stop` 回歸測試驗證逾時內退出，`docker rm -f` 則為 `SIGKILL` 路徑不經轉發。
- **[Risk] 多網路 `docker attach` 與 `--init` 的 TTY 競態** → Mitigation：保留 entrypoint 中 `stty size` 等待 10*0.2s 的邏輯；`--init` 不改變 TTY 尺寸協商。
- **[Risk] daemon 化後 `rtk` 日誌不可見** → Mitigation：維持 `> /dev/null 2>&1 &` 的靜默策略，與現狀一致；除錯時可暫改為寫檔觀察。
- **[Trade-off] PID 1 變為 `tini` 而非 `herdr`** → 好處是正確回收孤兒，代價是 `ps` 中 PID 1 顯示為 `tini`，`herdr` 為 PID 7 左右；對使用者無可見差異，文件需說明。

## Migration Plan

1. 修改 `scripts/coding-agent.zsh` 兩處 `docker run` 基礎參數加入 `--init`；修改 `agent/lib/common.sh` 的 `initialize_rtk` 為 daemon 化。
2. 本地驗證：
   - 單網路：`coding-agent` 啟動後 `ps -o pid,ppid,stat,cmd` 無 `Z`，`docker inspect --format '{{.HostConfig.Init}}'` 為 `true`，且 supervisor `sh`（`setsid sh -c 'rtk ...'`）PPID 為 1。
   - 多網路：先 `docker network create net1` 與 `docker network create net2`，再 `coding-agent --network net1 --network net2` 能連接第二網路並 `attach` 成功。
   - `--host-network`：`coding-agent --host-network` 正常 attach。
   - `docker stop` 與 `docker rm -f` 回歸：前者在逾時內退出，後者強制移除。
3. 回滾：移除 `--init` 並還原 `initialize_rtk` 為原 `( ... ) & disown`，即回退至原行為，無資料遷移或 volume 變更。
4. 部署：更新 host 端 `scripts/coding-agent.zsh`（重載 `source` 生效）與重建 image（`make build-coding-agent`）以納入 `common.sh` 調整；僅前者為必要，後者為完整修復。

## Open Questions

- 無。`--init` 的孤兒回收需搭配 daemon 化已在 p5 codex 二次 review 中確認；`herdr-machine.sh` 是否跟進屬後續獨立提案。
