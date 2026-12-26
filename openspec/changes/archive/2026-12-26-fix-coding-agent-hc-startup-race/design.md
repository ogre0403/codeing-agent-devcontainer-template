# Design

## Context

目前兩個 `coding-agent` 啟動器在 `docker run` 後輪詢 `hc server status --json`；共享入口 `agent/herdr-remote-entrypoint.sh` 在 `common_init`（含可選的 `gosu` 降權）後執行 `hc server start`。隔離測試顯示 `hc 0.1.23` 的 `status` 可能建立核心；後續 `start` 沿用既有 PID。`start` 先跑則能保留空字串和非空值。

## Goals / Non-Goals

**Goals:** Bash 與 Zsh 在現有逾時與清理流程下，以相同方式判定就緒；在容器入口確認啟動前不執行可能自動啟動核心的命令。

**Non-Goals:** 不修改上游 `hc`、環境變數轉發清單、工作區掛載或 `--via` 介面；不調整 `herdr-machine.sh` 常駐模式與後續健康監控策略。

## Decisions

1. **由容器入口發布就緒訊號。** 兩個啟動器傳入同一個內部開關，讓共享入口只在 `coding-agent` 模式下使用此流程。入口在初始化、降權完成後執行有逾時的 `hc server start --json`，要求退出碼為零、無錯誤欄位，且回應含正整數 PID 與非空版本。成功才在既有隔離 tmpfs 中寫入就緒檔，再進入原有監控；啟動失敗直接回報，不用 `status` 嘗試補啟動。發布前收到停止訊號不得發布就緒。舊版 `status` 作為啟動探測會重現競態；僅檢查 socket 檔案則無法確認入口已成功啟動核心。
2. **宿主只讀取就緒訊號。** 沿用 `docker inspect` 判斷容器是否仍在執行，以既有 `docker exec` 帳號檢查就緒檔；探測呼叫本身也須有界。就緒檔放在每次啟動專用的 tmpfs，且由入口在本次啟動成功後發布，不寫入共用的持久化卷，也不包含環境變數值。較舊映像不會建立該檔；禁止以 `status` 作為相容回退。

## Risks / Trade-offs

- [啟動器與映像不同步] → 更新時一併重建映像、重新安裝 shell 函式；等待失敗提示檢查映像版本與啟動日誌。
- [延遲或失敗的啟動] → 保留有界等待、診斷與容器清理；以可控制的啟動延遲測試時序，避免用多跑幾次當作驗證。

## Migration Plan

重建 `codeing-agent-devcontainer:standalone`，重新執行 `scripts/install-coding-agent.sh` 並在目標 shell 載入新版函式，之後重建需修正的容器。既有容器不會被就地更新。回退時將映像與 shell 函式一併回退，原本的啟動競態也會恢復。
