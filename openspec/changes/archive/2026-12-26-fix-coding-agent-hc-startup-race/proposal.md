# Proposal

## Why

`coding-agent` 的就緒探測可能搶在容器入口前啟動 `hc`。在 `hc 0.1.23` 已重現：`status` 先跑時，核心未取得 Docker 已傳入的環境變數，後續 `start` 也不會補載入。

## What Changes

- 由容器入口啟動 `coding-agent` 的核心；Bash 與 Zsh 啟動器只讀取就緒狀態。
- 確保既有轉發清單內的非空值與空字串都能由核心啟動的程序讀到。
- 舊映像不支援新的就緒訊號時，啟動會失敗並提示重建映像。

## Capabilities

### New Capabilities

無。

### Modified Capabilities

- `coding-agent-launcher`：就緒探測不得啟動核心；啟動成功後核心必須保留既有環境變數。

## Impact

影響 `scripts/coding-agent.bash`、`scripts/coding-agent.zsh`、`agent/herdr-remote-entrypoint.sh` 的 `coding-agent` 啟動路徑及驗證。`setup-dev-box` 無須修改；`herdr-machine.sh` 管理的常駐模式及其既有規格不在本次範圍。
