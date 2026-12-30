# Spec Delta

## MODIFIED Requirements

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
