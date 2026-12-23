# Tasks

## 1. 建立 Bash 版 coding-agent 實作

- [x] 1.1 建立 `scripts/coding-agent.bash`，完整移植 `scripts/coding-agent.zsh` 所有邏輯，替換 zsh 專有語法為 bash 等價（`${var##*/}`/`basename`、`tr` 小寫、`abs_path()` 以 `realpath -m`/`readlink -f`/`cd+pwd` 降級、`printf '%q'`、`printf '%s\n' >&2`、`"${arr[@]:1}"`、`${var:0:32}`、`[[ =~ ^t[0-9]+$ ]]` 等），並驗證 `bash -n scripts/coding-agent.bash` 與 `bash -c 'source scripts/coding-agent.bash; type coding-agent'` 皆成功且不含 zsh 殘留
- [x] 1.2 實作 mock 驗證：以 PATH 注入假 `docker`/`hc`/`sleep`/`date` 記錄 argv，mock 回應 `docker inspect`→Running=true、`docker exec hc server status`→含 pid/version JSON、`docker network connect`→成功，固定 `PWD` 與時間戳，分別在 bash 與 zsh 下執行相同參數組合（無參數、單/多 `--network`、`--host-network`、`--rw-volume`/`--ro-volume`、`--no-default-workspace`、錯誤參數）比對容器名稱、machine_name、workspace_mounts、錯誤訊息一致；驗證 `shellcheck --shell=bash scripts/coding-agent.bash` 無 error（若未安裝則以 `bash -n` 為準）
- [x] 1.3 建立 `scripts/devcontainer-aliases.bash`（複製並確認 bash 相容），驗證 `bash -n scripts/devcontainer-aliases.bash` 與 `zsh -n scripts/devcontainer-aliases.zsh` 皆通過，且 `bash -c 'source ...; type devcontainer; alias devcontainer-stop'` 與 `zsh -c 'source ...; type devcontainer'` 皆成功，mock docker argv 一致

## 2. 重構安裝腳本支援自動判斷

- [x] 2.1 重構 `scripts/install-coding-agent.sh` 參數解析：新增 `--shell bash|zsh|auto`，`--file` 與 `--shell` 正交化（`--file` 僅覆蓋路徑，`--shell` 決定內容），新增 `CODING_AGENT_SHELL` 環境變數支援（`--shell` 優先於環境變數），更新 `usage()` 與 `--help` 說明，並驗證：`--help`/`-h` 以 0 退出至 stdout，不修改檔案；未知選項、`--shell` 非法值、`CODING_AGENT_SHELL` 非法值、`--file` 缺參數時輸出至 stderr 且非零退出、不修改檔案
- [x] 2.2 實作 shell 自動判斷邏輯（父進程鏈 `ps -o comm=` 遞迴追溯至多 3 層、取最近可識別 shell → `basename $SHELL` fallback；父進程優先於 `$SHELL`），並依結果選擇預設 target（bash→`$HOME/.bashrc`，zsh→`${ZDOTDIR:-$HOME}/.zshrc`）與對應 source_file 組合，驗證在可識別的 bash/zsh 父進程環境下無參數或 `--shell auto` 時正確判定，驗證衝突情境（父進程 bash + `$SHELL` zsh 以父進程為準），以及多層祖先同時含 bash/zsh 時取最近者
- [x] 2.3 實作無法判斷時的報錯：當父進程鏈與 `$SHELL` 皆無結論時輸出 `Unable to detect shell. Please specify --shell bash|zsh` 至 stderr 且非零退出，不修改任何檔案；驗證 `--file /tmp/custom-rc` 單獨使用但無法判斷時同樣報錯，而 `--file /tmp/custom-rc --shell bash` 可正確寫入 bash 版至指定路徑，`--shell auto --file /tmp/custom-rc` 亦依偵測結果正確寫入
- [x] 2.4 驗證 `CODING_AGENT_SHELL` 行為：無參數且設 `CODING_AGENT_SHELL=bash` 時正確安裝至 bashrc；`CODING_AGENT_SHELL=auto` 視為非法值報錯；同時有 `--shell zsh` 時以參數為準，同時有 `--shell auto` 時觸發自動偵測而非採用環境變數
- [x] 2.5 更新 start/end marker 處理與成功提示：共用同一對 marker，安裝時移除所有舊區塊再寫入新區塊，確保同一檔案內僅單一區塊、無跨污染；輸出 `Installed coding-agent() [bash|zsh] in <path>` 明確標示類型與路徑；驗證僅抽取 marker 區塊至暫存檔後以 `bash -c 'source <extracted>; type coding-agent; type devcontainer'` / `zsh -c '...'` 皆可載入，且重複安裝或跨 shell 覆蓋（先 zsh 後 bash 至同一檔案）不產生重複區塊、舊內容被正確覆蓋
- [x] 2.6 驗證向後相容：顯式 `--shell zsh` 無參數時安裝至 `${ZDOTDIR:-$HOME}/.zshrc` 與舊版行為一致；`--shell bash --file /tmp/testrc` 與 `--shell zsh --file /tmp/testrc` 分別寫入對應內容且路徑皆為 `/tmp/testrc`

## 3. 測試與文件

- [x] 3.1 新增或更新 smoke test：涵蓋 bash/zsh 雙版本 `coding-agent` 載入與參數解析（mock docker/hc/sleep）、安裝腳本自動判斷成功/失敗/衝突、`CODING_AGENT_SHELL`、`--file`/`--shell` 正交組合、重複安裝與跨 shell 覆蓋、抽取區塊載入驗證，驗證測試腳本在兩種 shell 下皆通過
- [x] 3.2 更新 `README.md` 或相關文件，說明 bash/zsh 雙 shell 支援、最低 bash 3.2+ 需求、`install-coding-agent.sh` 自動判斷行為與 `--shell`/`--file`/`CODING_AGENT_SHELL` 正交用法，並驗證文件中範例指令可直接執行

## 4. 驗證與清理

- [x] 4.1 執行 `openspec validate --changes add-bash-support-coding-agent --strict` 確認無錯誤或警告，並在 bash 與 zsh 下以 mock 環境手動測試完整安裝流程（`install-coding-agent.sh --shell <type> --file <tmp>` → 抽取 marker 區塊 → `bash/zsh -c 'source <extracted>; coding-agent --unknown-option'` 錯誤訊息正常且可載入）
