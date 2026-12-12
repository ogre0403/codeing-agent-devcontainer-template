# Proposal

## Why

目前 `coding-agent` 以 `coding-agent()` shell function 啟動容器時，容器內會長期殘留 zombie process（實測 `ps aux` 顯示 `[herdr-entrypoin] <defunct>` 與 `[bash] <defunct>`，PPID 皆為 1）。原因是 `agent/lib/common.sh` 的 `initialize_rtk()` 以 `( ... ) & disown` 在背景執行初始化，而 `agent/herdr-entrypoint.sh` 隨後 `exec herdr` 替換自身；背景任務尚未結束時父進程變為 PID 1 的 `herdr`，但 `herdr` 不是 init，不會回收 `SIGCHLD`，導致 defunct 無法被 reaping。此問題會隨容器存活時間累積，且 `ps` 輸出常被誤判為容器異常。修復應只改進 `coding-agent`，不影響既有功能與操作方式。

## What Changes

- 在 `scripts/coding-agent.zsh` 的所有 `docker run` 呼叫中加入 `--init`，讓 Docker 在容器內注入 `tini`（`docker-init`）作為 PID 1，負責轉發信號與回收被重指派至 PID 1 的孤兒 zombie，包含：
  - 單一網路／無網路／`--host-network` 路徑：`docker run --rm -it --init`
  - 多網路路徑：`docker run --rm -dit --init`（隨後 `docker network connect` + `docker attach` 流程不變）
- 調整 `agent/lib/common.sh` 的 `initialize_rtk()` 背景化方式為可被 PID 1 回收的 daemon 化模式：外層 subshell 以前景執行 `setsid ... &` 後立即退出，由 entrypoint shell 同步回收中間進程，使 supervisor `sh`（`setsid sh -c 'rtk ...'`）被重指派至 PID 1 的 `tini`，而非 `exec` 後的 `herdr`；supervisor 會等待其 `rtk` 子進程完成，結束後再由 `tini` 回收。為限制影響範圍，`coding-agent` 僅在 `scripts/coding-agent.zsh` 經 `common_run_args` 注入 `CODING_AGENT_ZOMBIE_FIX=1` 環境變數，`common.sh` 僅當該變數啟用時採用 daemon 化，否則保留原有 `( ... ) & disown` 行為，確保 `scripts/nvim.zsh`（無 `--init`）與 `agent/herdr-remote-entrypoint.sh` 的行為不受影響
- 保持 `common_run_args`、`workspace_mounts`、`agent_home_volumes`、`host_env_args` 等既有參數與組合邏輯不變；`docker_run_args` 與 `attached_run_args` 僅增加 `--init`，並新增單一環境變數 `CODING_AGENT_ZOMBIE_FIX=1`
- 文件僅補充 `--init` 與 daemon 化背景任務的用途與驗證方式，不改變 `README` 中 `coding-agent()` 的使用範例與參數介面
- **範圍說明**：`agent/lib/common.sh` 被四個 entrypoint（`entrypoint.sh`、`herdr-entrypoint.sh`、`nvim-entrypoint.sh`、`herdr-remote-entrypoint.sh`）共用，本次透過 `CODING_AGENT_ZOMBIE_FIX=1` 條件化，僅 `coding-agent` 容器（有 `--init` 且注入該變數）啟用 daemon 化；`scripts/herdr-machine.sh` 與 `agent/herdr-remote-entrypoint.sh` 的 remote 路徑需另案同時補上 `--init` 與該環境變數才能完整受益

## Capabilities

### New Capabilities

- `coding-agent-launcher`: 定義 `coding-agent()` 作為 host 端容器啟動器的行為契約，包含容器建立參數、網路掛載策略、工作區掛載、以及 PID 1 生命週期與 zombie 回收保證

### Modified Capabilities

- 無。本次不修改既有 `container-image-maintainability` / `container-build-reproducibility` / `container-image-size` 的需求；若後續需將 `--init` 納為 image 層級的通用保證，可另案擴充既有 spec

## Impact

- 影響檔案：`scripts/coding-agent.zsh`（`--init` + `CODING_AGENT_ZOMBIE_FIX=1`）、`agent/lib/common.sh`（條件化 daemon 化，僅當 `CODING_AGENT_ZOMBIE_FIX=1` 時啟用）
- 影響行為：容器內 `ps aux` 不應再出現 `<defunct>`；`docker run --init` 由 Docker daemon 注入 `tini`，不需在 image 內預裝；`tini` 作為 PID 1 僅回收被重指派至 PID 1 的孤兒，搭配 daemon 化後 `herdr` 不再是背景任務的父進程，兩者共同消除 zombie；信號轉發由 `tini` 處理，`docker stop`（`SIGTERM`）與 `docker rm -f`（`SIGKILL`）行為維持不變
- 相依風險：需 Docker 支援 `--init`（本專案基線已滿足，現代 Docker 皆支援）；`tini` 作為 PID 1 時 `herdr` 為其子進程，不影響 `herdr` 的 TTY 尺寸等待邏輯與 `WORKSPACE_FOLDER` 處理
- 驗證：手動 `coding-agent` 啟動後 `ps -o pid,ppid,stat,cmd` 確認 PID 1 為 `tini`/`docker-init` 且無 `Z` 狀態，`docker inspect --format '{{.HostConfig.Init}}'` 為 `true`，多網路 `--network` 與 `--host-network` 回歸測試
