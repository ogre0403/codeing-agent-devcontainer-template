# Tasks

## 1. 程式碼修正 — coding-agent 啟動參數與背景任務 daemon 化

- [x] 1.1 在 `scripts/coding-agent.zsh` 將 `docker_run_args` 基礎參數由 `docker run --rm -dit` 改為 `docker run --rm --init -dit`，並加入 `-e CODING_AGENT_ZOMBIE_FIX=1` 至 `common_run_args`，驗證多網路路徑（需先 `docker network create net1` 與 `docker network create net2`，再 `coding-agent --network net1 --network net2`）仍能依序執行 `docker run` → `docker network connect` → `docker attach`，且 `docker inspect --format '{{.HostConfig.Init}}'` 回報 `true`
- [x] 1.2 在 `scripts/coding-agent.zsh` 將 `attached_run_args` 基礎參數由 `docker run --rm -it` 改為 `docker run --rm --init -it`，並驗證單一網路／無網路／`--host-network` 路徑的 TTY 互動與 `herdr` 的 `stty size` 等待邏輯仍正常，且 `ps -o pid,ppid,cmd` 顯示 PID 1 為 `tini`/`docker-init`
- [x] 1.3 在 `agent/lib/common.sh` 將 `initialize_rtk()` 的兩個分支（`gosu` 與非 `gosu`）由 `( ... ) & disown` 改為條件化 daemon 化：僅當 `CODING_AGENT_ZOMBIE_FIX=1` 時以前景 `( setsid sh -c '...' < /dev/null > /dev/null 2>&1 & )` 執行並由 entrypoint shell 同步回收中間進程，使 supervisor `sh`（`setsid sh -c 'rtk ...'`）PPID 為 1（其內 `rtk` 子進程由 supervisor 等待回收），否則保留原行為，並驗證存活期間 `ps -o pid,ppid,cmd` 中 supervisor `sh` PPID 為 1，且 `zsh -n scripts/coding-agent.zsh` 與 `sh -n agent/lib/common.sh` 語法檢查皆通過
- [x] 1.4 執行 `make build-coding-agent` 重建 image 以納入 `common.sh` 調整，並驗證 `docker images codeing-agent-devcontainer:standalone` 更新時間為最新，後續 2.x 驗證皆基於新 image
- [x] 1.5 確認 `common_run_args`、`workspace_mounts`、`agent_home_volumes` 等參數組合與容器命名、`HOST_PROJECT_PATH` / `WORKSPACE_FOLDER` 設定保持不變，僅增加 `--init` 與 `CODING_AGENT_ZOMBIE_FIX=1`，以對比 `docker inspect --format '{{json .HostConfig.Binds}}'` 與 `docker inspect --format '{{json .Config.Env}}'` 與改動前一致（除新增變數外）作為驗證

## 2. 驗證 — zombie 消除與行為不回歸

- [x] 2.1 在容器內分兩階段驗證：(a) 存活期間 `ps -o pid,ppid,cmd` 顯示 supervisor `sh`（`setsid sh -c 'rtk ...'`）PPID 為 1（與 `herdr` 為兄弟）；(b) 該 supervisor 結束後 `ps -o stat,cmd` 無 `Z` 且 `ps aux | grep -c defunct` 為 0，證明中間進程已被 entrypoint shell 回收、supervisor 被 `tini` 回收，且 supervisor 已等待其 `rtk` 子進程
- [x] 2.2 驗證容器內 `herdr`、`opencode`、`nvim` 等工具仍可執行（例如 `herdr --help`、`opencode --version`、`nvim --version` 顯示版本且退出碼為 0），確認 `--init` 與 daemon 化不影響既有工具行為；另以 `docker kill -s SIGINT <container>` 驗證 `SIGINT` 亦能經 `tini` 轉發至 `herdr`；並以 `nvim` 容器（經 `scripts/nvim.zsh` 啟動）驗證其內 `env | grep CODING_AGENT_ZOMBIE_FIX` 無輸出且行為與改動前一致，證明條件化未影響其他 entrypoint
- [x] 2.3 回歸測試多網路與 `--host-network`：分別以 `coding-agent --network net1 --network net2`（`net1`/`net2` 為已建立的 Docker network）與 `coding-agent --host-network` 啟動，驗證 `docker network inspect` 中容器已連接所有指定網路，`docker attach` 的 `Ctrl-p Ctrl-q` 僅 detach 而不終止容器，`herdr` 正常顯示且主進程退出後容器依 `--rm` 自動清理；另以 `docker stop` 驗證 `SIGTERM` 轉發在逾時內退出，以 `docker rm -f` 驗證 `SIGKILL` 強制移除

## 3. 文件與發布

- [x] 3.1 更新 `README.md` 或 `scripts/coding-agent.zsh` 內註解（如有描述 `docker run` 行為處）補充 `--init` 用於 zombie 回收的說明，並以 `grep -rn "init" README.md scripts/coding-agent.zsh` 能定位到該說明作為驗證
- [x] 3.2 執行 `openspec validate --change fix-coding-agent-zombie --strict` 確保 proposal / spec / design / tasks 皆通過驗證，無缺漏或格式錯誤
