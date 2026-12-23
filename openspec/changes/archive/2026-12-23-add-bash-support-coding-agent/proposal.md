# Proposal

## Why

目前 `scripts/coding-agent.zsh` 僅能在 zsh 下執行，使用大量 zsh 專有語法（`${PWD:t}`、`${var:l}`、`${2:A}`、`${(q)}` 等），在 bash 環境下會直接失敗；`scripts/install-coding-agent.sh` 亦寫死安裝至 `~/.zshrc` 並注入 zsh 專用程式碼，導致 bash 使用者無法使用 `coding-agent` 容器啟動器。隨著團隊與 CI 環境中 bash 仍為主流 shell，需提供 bash 等價實作並讓安裝腳本自動適配當前 shell。

## What Changes

- 新增 `scripts/coding-agent.bash`：將 `coding-agent.zsh` 完整移植為 bash 相容版本，行為、參數介面（`--network`、`--host-network`、`--rw-volume`、`--ro-volume`、`--no-default-workspace`）、容器命名、掛載邏輯、就緒探測與 `--via` 輸出保持與 zsh 版一致。最低支援 bash 3.2+（macOS 預設版本），一律使用 bash 3.2 相容寫法（如 `tr` 而非 `${var,,}`）。
- 新增 `scripts/devcontainer-aliases.bash`（複製現有 `devcontainer-aliases.zsh` 並確認 bash 相容）：提供 bash 可用的 alias 集合。
- 重構 `scripts/install-coding-agent.sh`：
  - 自動偵測「將載入 rc 檔的互動式 shell」（定義見設計），並支援 `--shell bash|zsh|auto`、`--file <path>` 與環境變數 `CODING_AGENT_SHELL=bash|zsh` 明確指定。無法判定時 SHALL 以非零退出並提示使用者使用 `--shell`，而非靜默選錯。
  - 參數優先順序：`--shell` > `CODING_AGENT_SHELL` > 自動偵測；`--file` 僅覆蓋目標路徑，不隱含 shell 類型；shell 類型由 `--shell`/`CODING_AGENT_SHELL` 或自動偵測決定；`--shell auto` 即執行自動偵測流程（`CODING_AGENT_SHELL` 僅接受 `bash`/`zsh`，`auto` 視為非法）。
  - 預設行為：若未指定 `--file`/`--shell`/`CODING_AGENT_SHELL`，依偵測結果選擇對應的 rc 檔（bash→`$HOME/.bashrc`，zsh→`${ZDOTDIR:-$HOME}/.zshrc`）與對應的 alias script。
  - 更新 `start_marker`/`end_marker` 處理邏輯，確保重複安裝不產生重複區塊，且不跨 shell 污染。
  - 保持向後相容：顯式 `--file`/`--shell`/`CODING_AGENT_SHELL` 仍可覆蓋自動判斷，既有 zsh 使用者以 `--shell zsh` 可精確還原舊行為。
- 更新文件與安裝提示訊息，明確標示已安裝的 shell 類型與目標路徑（如 `Installed [bash] in ~/.bashrc`）。

## Capabilities

### New Capabilities

- （無新增獨立 capability，本變更為既有 capability 的多 shell 支援擴充）

### Modified Capabilities

- `coding-agent-launcher`: 擴充需求以涵蓋 bash 與 zsh 雙 shell 等價行為，包含安裝腳本自動判斷 shell 並採用對應 alias script 的能力。

## Impact

- 影響檔案：`scripts/coding-agent.bash`（新增）、`scripts/devcontainer-aliases.bash`（新增或確認）、`scripts/install-coding-agent.sh`（修改）、`README` 或相關文件（視需要更新）。
- 相容性：zsh 既有使用者不受影響；bash 使用者新增支援。`install-coding-agent.sh` 預設安裝目標由固定 `~/.zshrc` 改為自動判斷，屬行為變更但可透過 `--file`/`--shell` 顯式指定回復舊行為，需在 CHANGELOG 註記。
- 依賴：無新增外部依賴；最低支援 bash 3.2+、zsh 5.9+，全量使用 bash 3.2 相容語法。
- 風險：需確保 bash 與 zsh 版邏輯完全等價（以 mock docker/hc 固定環境比對驗證），避免容器參數或掛載差異；自動判斷在獨立程序中本質為 best-effort，需以明確的失敗提示而非靜默 fallback 來規避誤判。
