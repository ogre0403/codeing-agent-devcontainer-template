# Container 環境運作注意事項

> 你現在在容器內，行為與 host 不一樣。

## 瀏覽器 CDP
- 容器內要連 host 的 browser，請用 `http://0.250.250.254:9222`，不是 `localhost:9222` / `127.0.0.1:9222`
- 範例：`chrome-devtools-mcp --browserUrl http://0.250.250.254:9222`、`agent-browser`、`playwright` 的 `browserURL` 都改此位址

## 檔案系統
- host 目錄掛進 `/workspaces/<repo>`，在容器內請操作 `/workspaces` 下路徑，不要用 host 絕對路徑
- `/workspaces`、`$HOME` 的權限與 host 不同，寫檔後 host 上可能顯示為 `root:root`

## 跨專案 codebase 查找
- 若提到的 codebase 不在當前目錄，往上一層尋找，通常皆已一起掛載
- 目錄為完整專案名稱，縮寫需自行對應，例如 `vps → virtualplatformservice`、`cs → cloudstorage`

## 網路
- `localhost` 在容器內指向容器自己，不是 host；要連 host 服務請用 `host.docker.internal` 或 `0.250.250.254`

## Host 操作
- 需對 host 本身做操作時，只能透過 SSH 連到實體 host 執行，不可直接假設容器內即是 host 環境
- Host IP 依容器 network 模式而定：`bridge` 用容器 network 的 gateway；`host` network 用 host 的 private IP（需實際查詢）

## Docker
- 本容器是 docker-outside-of-docker，透過掛入 host 的 `/var/run/docker.sock` 執行 `docker` 指令，實際跑在 host 上
- `docker run -v` / `docker compose` 的路徑掛載請寫 host 路徑，不是容器內的路徑，否則 host 找不到路徑會掛載失敗

## 節省 Token
- 優先用 `rtk` 和 `codegraph` 節省 token：CLI 輸出走 `rtk`，查 code 走 `codegraph`，避免原生指令的大量冗餘輸出

## 功能開發前
- 先確認容器內有無所需工具（例如 `command -v <tool>` 檢查）
- 缺工具時，可直接用 `docker exec` 以 root 身份進 `coding-agent` 容器安裝（本容器為 docker-outside-of-docker，可直接執行 `docker` 指令，無需回到 host）

### 缺少軟體時的安裝方式
若容器內缺少所需工具，可直接用 `docker exec` 以 root 身份進入 `coding-agent` 容器自行安裝。取得容器時建議用 image 名稱查詢，較不易出錯，但不保證唯一，仍需自行判斷。

> 注意：臨時安裝的套件在容器重建後會消失；若需長期保留，請更新 `Dockerfile` / `devcontainer.json`。
