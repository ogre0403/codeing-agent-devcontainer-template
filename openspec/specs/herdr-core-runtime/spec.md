# herdr-core-runtime Specification

## Purpose

定義容器內 `herdr-core`（`hc`）執行環境、獨立抽出的兩個 TUI 工具（`herdr-file-viewer`、`herdr-openspec`）、無 `sshd` 的常駐機器模式、本機互動入口與 agent skill 的可觀測行為契約。

## Requirements

### Requirement: 安裝固定版本之 herdr-core 並取代舊版 herdr

當 `INSTALL_HERDR=true` 時，映像檔 SHALL 於 `/usr/local/bin/herdr-core` 安裝固定版本且通過 SHA-256 校驗的 `herdr-core` 二進位檔，並於 `/usr/local/bin/hc` 建立指向 `herdr-core` 的符號連結；映像檔 MUST NOT 包含舊版 `/usr/local/bin/herdr`、`/opt/herdr` plugin registry 或 `_herdr` zsh completion。

#### Scenario: 預設建置提供 hc 與 herdr-core

- **WHEN** 以預設 build args（`INSTALL_HERDR=true`）建置並啟動映像檔
- **THEN** `hc --version` 與 `herdr-core --version` SHALL 皆回傳成功且完整版本字串等於 `hc ${HERDR_CORE_VERSION}`
- **AND** `/usr/local/bin/hc` SHALL 為指向 `herdr-core` 的符號連結，且 `command -v herdr` SHALL 回傳非零

#### Scenario: 關閉 INSTALL_HERDR 時完全省略且不下載編譯

- **WHEN** 以 `INSTALL_HERDR=false` 建置映像檔
- **THEN** 建置流程 SHALL NOT 下載 `herdr-core` 或編譯 `herdr-file-viewer` / `herdr-openspec`
- **AND** `/usr/local/bin/herdr-core`、`/usr/local/bin/hc`（含懸空 symlink）、`/usr/local/bin/herdr-file-viewer`、`/usr/local/bin/herdr-openspec`、`/opt/herdr-core` 與 `/opt/herdr-file-viewer` SHALL 皆不存在於 runtime 映像檔與其匯出 layers

### Requirement: 映像檔不再安裝 sshd

容器映像檔 MUST NOT 安裝 `openssh-server`（`sshd`）或提供 `INSTALL_SSHD` 建置開關；映像檔仍 SHALL 保留 `openssh-client`（`ssh`）供容器內出站連線使用。

#### Scenario: 預設與任意建置皆不含 sshd

- **WHEN** 檢查建置完成的映像檔與 `docker-bake.hcl` / `agent/Dockerfile` / `Makefile`
- **THEN** `command -v sshd` SHALL 回傳非零且 `openssh-server` 套件狀態 SHALL NOT 為 `install ok installed`
- **AND** `command -v ssh` SHALL 可用，且建置設定 SHALL NOT 宣告 `INSTALL_SSHD`

### Requirement: 抽出獨立可執行的 herdr-file-viewer 與 herdr-openspec

當 `INSTALL_HERDR=true` 時，建置流程 SHALL 直接從固定 commit 編譯 `smarzban/herdr-file-viewer` 與 `optioni/herdr-openspec`，並僅將 stripped 執行檔安裝至 `/usr/local/bin/herdr-file-viewer` 與 `/usr/local/bin/herdr-openspec`；映像檔 MUST NOT 安裝 `herdr-last`、`herdr-pane-id` 或保留原始碼 checkout。

#### Scenario: 獨立執行檔與設定可運作

- **WHEN** 在預設建置的容器內驗證 `herdr-file-viewer` 與 `herdr-openspec`
- **THEN** `/opt/herdr-file-viewer/config.toml` SHALL 存在並可供獨立模式直接讀取（無需 `HERDR_PLUGIN_CONFIG_DIR`），`XDG_CONFIG_HOME=/opt herdr-file-viewer --open-direction` SHALL 輸出預設方向 `right`，且當暫存 `XDG_CONFIG_HOME` 覆寫 `open_direction = "down"` 時 SHALL 輸出 `down`（驗證設定檔實際被解析）
- **AND** `/usr/local/bin/herdr-openspec` SHALL 為可執行檔，於非 TTY 環境執行 `herdr-openspec ui` 時 SHALL 輸出 `not a terminal` 並回傳退出碼 3

#### Scenario: 不殘留舊版 plugin 與原始碼

- **WHEN** 檢查預設建置之 runtime 映像檔
- **THEN** `herdr-last` 與 `herdr-pane-id` SHALL 不存在於 `PATH` 或 `/opt`
- **AND** `herdr-file-viewer` 與 `herdr-openspec` 的來源 checkout 與 `target/` 中間產物 SHALL 不存在於 runtime 映像檔

### Requirement: herdr-core 預設設定檔生效

當 `INSTALL_HERDR=true` 時，映像檔 SHALL 於 `/opt/herdr-core/config.toml` 提供受版控管理的設定檔，並搭配 `XDG_CONFIG_HOME=/opt` 使 `hc` 新建立的預設 shell terminal 使用 `/bin/zsh` login shell（`shell = ["/bin/zsh", "-l"]`）。

#### Scenario: 新建預設 shell 使用 zsh login shell

- **WHEN** 在容器內以預設環境（`XDG_CONFIG_HOME=/opt`）執行 `hc run --bg --name test-shell`
- **THEN** `/opt/herdr-core/config.toml` SHALL 存在且宣告 `shell = ["/bin/zsh", "-l"]`
- **AND** 新啟動的 `test-shell` terminal SHALL 實際以 `/bin/zsh -l` 執行

### Requirement: 本機互動入口啟動背景 hc server 並進入 zsh

預設互動容器入口（`agent/herdr-entrypoint.sh`）SHALL 在無自訂指令參數（預設啟動）時切換至 `WORKSPACE_FOLDER`（若存在，否則沿用當前工作目錄）、在 `hc` 可用時以固定環境於降權前嘗試準備 Core state（若掛載唯讀或權限準備失敗亦須記錄警告並降級，不得阻止進入 shell）並於有限逾時內啟動背景 `hc server start`，接著前景 `exec zsh -l`；傳入自訂指令時 SHALL 跳過 Core state 準備與啟動、保留當前工作目錄並直接 `exec "$@"`。

#### Scenario: 無額外參數預設啟動互動容器

- **WHEN** 不傳入自訂命令啟動容器（無論透過 `coding-agent` 或直接 `docker run -it`，包含未掛載 `/workspaces` 或 state 掛載唯讀的情況）
- **THEN** entrypoint SHALL 不因 `/workspaces` 缺失或 Core state 唯讀而中斷，確保背景 `hc server` 就緒（失敗或逾時時僅印警告並降級），接著前景進入互動 `zsh -l`
- **AND** 正常情況下前景 `zsh` 內執行 `hc server status` SHALL 回報核心執行中，且可直接使用 `hc`、`herdr-file-viewer` 與 `herdr-openspec`

#### Scenario: INSTALL_HERDR=false 時預設入口仍可正常進入 shell

- **WHEN** 以 `INSTALL_HERDR=false` 建置之映像檔預設啟動互動容器
- **THEN** entrypoint SHALL 略過 `hc server start` 而不報致命錯誤，並正常進入 `zsh -l`

#### Scenario: 傳入自訂指令維持透傳與原工作目錄

- **WHEN** 啟動容器並傳入自訂命令（例如 `docker run --rm -w /tmp "$IMAGE" sh -c 'pwd && exit 7'`）
- **THEN** entrypoint SHALL 跳過 Core state 權限操作與 `hc server start`、保留呼叫者工作目錄 `/tmp`、執行該自訂命令並回傳相同退出碼 `7`

### Requirement: 常駐機器模式改用 herdr-core 與 --via 連線（無需 sshd）

常駐機器啟動入口（`agent/herdr-remote-entrypoint.sh`）與宿主端管理腳本（`scripts/herdr-machine.sh`）SHALL 在 `common_init` 前固定 `HC_SESSION=default` 與 XDG 環境、啟動常駐 `hc server` 並以前景健康監控與訊號處理維持容器存活（未指定 `--no-state` 時驗證並掛載獨立帶標籤的 Core state volume，指定 `--no-state` 時不建立、掛載或刪除任何 state volume；不啟動 `sshd`），統一 `start`/`status`/`shell`/`--via` 環境，以嚴格 schema 驗證的 `hc server status --json` 探測就緒與健康，並以有序互斥鎖與歸屬檢核防護掛載與 `--fresh`。

#### Scenario: 常駐容器啟動、映像預檢、優雅停止與核心健康監控

- **WHEN** 執行 `./scripts/herdr-machine.sh start`（映像檔含 `INSTALL_HERDR=true`，無需 `sshd`）
- **THEN** 腳本 SHALL 在停止既有容器前先驗證新映像包含 `/usr/local/bin/hc`，驗證目標 state volume 非共用且歸屬合法後啟動容器，透過 `hc server status --json` 驗證退出碼 0 與合法 `pid > 0` / 非空 `version` 欄位，並輸出含合法 `hc` 機器名稱與安全引用參數的 `hc machine add --name <machine> --via 'docker exec -i ... sh -c'`（與跨主機 `docker -H ssh://<host>` 用法）
- **AND** 容器內執行 `hc server restart` SHALL NOT 中止容器，但當 `hc server` 超過寬限期仍持續不健康時容器 SHALL 以非零退出由 Docker `--restart unless-stopped` 復原
- **AND** `./scripts/herdr-machine.sh stop` 與 `start --replace` SHALL 先以有限逾時 `docker stop` 觸發優雅執行 `hc server stop`（並區分成功與逾時失敗日誌）後再移除容器

#### Scenario: host-user 模式下驗證 UID/GID/群組並統一 --via 連線環境

- **WHEN** 以 `CODING_AGENT_AS_HOST_USER=true` 執行 `./scripts/herdr-machine.sh start`
- **THEN** entrypoint SHALL 在 `common_init` 之前即驗證 `hc` 存在、固定 XDG/session 環境並拒絕空值/無效/`HOST_UID=0`，隨後以對應非 root 帳號透過 `gosu <username>` 執行並驗證實際 UID、GID、帳號名與必要 supplementary groups（任一失敗即報錯退出 1，不回退 root），且 Core state 與所有 session 子目錄權限 SHALL 符合 `0700`（雙向切換 root ↔ host-user 皆正確修正擁有權）
- **AND** `start` 就緒探測、`status`、`shell` 與輸出的 `--via` 範例 SHALL 使用同一套 `-u`、HOME、XDG、`HC_SESSION=default` 與空 `HC_SOCKET`/`XDG_RUNTIME_DIR` 設定，使 `--via` 以無 TTY、無額外 stdout 的 byte stream 連至同一個核心 socket

#### Scenario: 狀態查詢、--no-state、volume 歸屬防護與 --fresh 安全清理

- **WHEN** 對常駐機器執行 `start`（含 `--no-state`）、`status` 或 `stop --fresh`（含容器已不存在的情況）
- **THEN** `status` SHALL 自動自目標容器偵測實際執行 `hc server` 的帳號並執行 `hc server status` 輸出人讀狀態；`start --no-state` SHALL NOT 建立、掛載或刪除任何 state volume（與 `--fresh` 同時指定時以退出碼 2 拒絕）
- **AND** `start` 與 `--fresh` SHALL 在前置檢查必要依賴（含 `python3`）後依固定鎖順序（先機器鎖，再依字典序取涉及之 volume 鎖；由執行臨界區的進程本身持鎖並於呼叫外部命令時關閉鎖 FD 副本，於鎖內以實際 `docker inspect` / `docker volume inspect` 狀態為準並對宿主端探測使用跨平台 `python3` 單調時鐘逾時包裝）序列化，於**停止任何容器或刪除任何 volume 之前**先完成全部候選 volume 之非破壞性驗證，拒絕掛載或刪除任一共用 volume（含 `HERDR_MACHINE_NVIM_*_VOLUME` 自訂值）、無雙標籤或屬於他機/他容器的 volume（驗證失敗時既有容器與既有 volume SHALL 完整保留）
- **AND** 容器已不存在時執行 `stop --fresh` SHALL 依雙標籤（`herdr.machine.name=$NAME` + `herdr.machine.role=core-state`）查找候選 volume（0 個則安全完成、恰好 1 個則安全移除、多個有歧義時拒絕並要求顯式指定 `HERDR_MACHINE_STATE_VOLUME`）；執行 `start --fresh` SHALL 在完成既有容器與專屬 volume（含新指定目標 volume 若已存在且歸屬本機）的清理後繼續建立新 volume 並啟動新容器（查無舊 volume 時不得提前結束），且任何 `docker volume rm` 失敗 SHALL 如實回報並退出非零

### Requirement: Agent Skill 安裝改用 hc --skill

`agent/install_skills.sh` SHALL 在 `hc` 可用時於目的目錄同檔案系統建立暫存檔並原子替換安裝 `hc --skill` 至 `~/.agents/skills/herdr-core/SKILL.md`，安裝成功後移除不再使用的舊版 `~/.agents/skills/herdr`；在 `hc` 不可用時 SHALL 安全跳過而不中斷後續技能安裝。

#### Scenario: 安裝 herdr-core skill 並移除舊版 herdr skill

- **WHEN** 在已安裝 `hc` 的環境（含既有 volume 遺留 `~/.agents/skills/herdr`）執行 `agent/install_skills.sh`
- **THEN** `~/.agents/skills/herdr-core/SKILL.md` SHALL 僅於 `hc --skill` 成功且非空後透過同目錄暫存檔原子替換建立
- **AND** 替換成功後舊版 `~/.agents/skills/herdr` SHALL 被移除

#### Scenario: 無 hc 環境不中斷其餘技能安裝

- **WHEN** 在未安裝 `hc` 的環境（如 `INSTALL_HERDR=false`）執行 `agent/install_skills.sh`
- **THEN** 腳本 SHALL 跳過 `herdr-core` skill 安裝（不產生空的 `SKILL.md`）並繼續完成其餘技能安裝
