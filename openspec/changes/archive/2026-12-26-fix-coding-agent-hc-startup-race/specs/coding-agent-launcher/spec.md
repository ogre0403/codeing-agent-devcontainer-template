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
- **THEN** 函式 SHALL 在背景啟動容器，於有限時間內等候容器入口確認核心就緒後立即返回宿主 shell（不佔用前景 TTY）
- **AND** 輸出之 `hc machine add --name <alias> --via 'docker exec -i ... sh -c'` SHALL 可直接讓 `hc` / `hc-tui` / `herdr-app` 接入容器內核心

#### Scenario: Bash 與 zsh 行為一致

- **WHEN** 同一參數組合分別在 bash（`source scripts/coding-agent.bash`）與 zsh（`source scripts/coding-agent.zsh`）下執行，且 Docker 與計時相關命令由記錄 argv 的 mock 模擬
- **THEN** 兩者產生的 `docker run` 參數、容器名稱規則、工作區掛載 SHALL 完全一致
- **AND** 就緒等待、連線輸出與錯誤訊息（未知選項、重複 workspace 名稱、互斥參數等）SHALL 在兩種 shell 下行為一致

## ADDED Requirements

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
