# Proposal

## Why

遷移至 `herdr-core`（`hc`）的 Client/Core 分離架構後，現有的 `scripts/init-workspace.sh` 僅負責建立一組固定裸名（`opencode`、`codex`、`file-viewer`、`openspec`、`git`、`shell`）的具名背景 terminals，未在 `herdr-core` 內寫入 client 端共享的佈局結構，且因 `hc run --name` 在同一個 `(machine, session)` 的 live terminals 之間要求名稱唯一、加上單一受管工作區假設，導致在 `folder_A` 建立工作區後再於 `folder_B` 執行時會被擋下（或被迫以 `--reset --force` 清除 `folder_A`）。當使用者於多個專案目錄重複執行以建立各自的三 tab 工作區，並以社群 TUI 客戶端 `hc-tui`（`followcat/hc-tui`）或官方桌面 GUI `herdr-app`（`herdrdev/herdr-app`）連線檢視時，無法在同一 Core 並存多個各自具備三 tab 與分割比例的工作區。

經檢視固定版本之 `herdr-app`（commit `3b155aa`）與 `hc-tui`（commit `2004b71`）原始碼及實測 `herdr-core`（`hc 0.1.23`），兩個客戶端皆讀取目標機器 `herdr-core` 內名為 `herdr-app` 的同一份 JSON document（透過 `doc.get` / `doc.set`）以同步多個 `spaces`、tab、pane tree 與 `size.weight` 分割比例。讓 `scripts/init-workspace.sh` 改以於目標 Core 解析後之 canonical `--cwd` 產生的決定性 terminal `--name`（`<role>-<sha256(canonical_cwd)[:16]>`）搭配 labels 隔離各工作區，在既有預檢中完成本機閘道能力與目標文件唯讀預檢，並於完成受管 terminals 建立與快照核對後以版本化 CAS 同步寫入 `herdr-app` document 中歸屬該 `--cwd` 的 `SharedSpace`（完整保留其他 `cwd` 的工作區與使用者手動 spaces）及補齊對應的 `herdr.*` terminal labels，即可在同一 `(machine, session)` 多次執行並讓多個工作區於 `hc-tui` 與 `herdr-app` 一致呈現。

## What Changes

- **多工作區（per-`cwd`）並存與決定性 terminal 命名**：
  - 每個 `(machine, session)` 支援依目標 Core 上解析之 canonical `--cwd` 隔離的多組受管工作區並存（例如先於 `folder_A` 執行、再於 `folder_B` 執行，兩組 6 terminals 與兩個 3-tab `SharedSpace` 皆並存於同一目標機器/session，互不衝突亦互不覆寫）。
  - `hc run --name` 改採依 canonical `--cwd` 產生的決定性名稱 `<role>-<sha256(canonical_cwd)[:16]>`（64-bit 摘要，如 `file-viewer-0123456789abcdef`，最長 28 字元，符合 `hc` `1-32` `[a-z0-9_-]` 限制；不依賴目錄 basename，降低同名資料夾衝突機率；若萬一發生有限摘要碰撞而與其他健康 `cwd` 受管 terminal 撞名，即使在 `--reset --force` 下亦採 fail-closed 拒絕清除以保護其他健康工作區），同時以 `managed_by=init-workspace`、`role=<role>`、`workspace_cwd=<canonical_cwd>` labels 識別工作區歸屬（並對既有的同 `cwd` 舊裸名受管 terminals 維持向後讀取相容，於一般重跑續用、於 `--reset` 平滑遷移為 `<role>-<hash16>`）。
  - `--reset` 與 `--reset --force` 嚴格限定於目標 `--cwd` 自有記錄及未受其他 space 引用的直接佔用目標 `--name` 非受管衝突項目，絕不清除其他健康 `cwd` 的受管 terminals（含有限摘要撞名情境採 fail-closed）或自動刪除其他 `cwd` 的受管 space；無法確證角色或歸屬之損毀受管記錄亦採 fail-closed 拒絕自動清除。
- **前置唯讀協定與文件預檢（零變更前）**：在 `scripts/init-workspace.sh` 執行任何 `kill`/`rm`/`run` 之前，先透過 `hc connect` 進行純文字 JSON-RPC `hello`（驗證本機閘道宣告 `doc.get`/`doc.set`）並對實際目標機器（本機或 `--on <machine>`）執行唯讀 `doc.get("herdr-app")`，驗證目標端可讀取、整份文件符合 `herdr-app@3b155aa` 已知解碼欄位的完整型別與巢狀結構、目標受管 space 索引落於 `hc-tui@2004b71` 可見上限（`< 1024`）且整份文件空間數符合容量上限（`<= 1024`）、同 `cwd` 受管 space 無重複、受管 space 標記無矛盾、無跨 space terminal 引用重疊（含將被清理之項目）、無未授權非標準 mod/floating 內容衝突，避免在破壞性 `--reset` 清除既有 terminals 後才發現目標不支援或文件損毀／衝突（註：遠端實際 `doc.set` 寫入能力於階段三呼叫時驗證，失敗則明確報錯退出非零）。
- **共享 `herdr-app` document 佈局同步（階段三）**：完成既有階段一／二與目標 `--cwd` 受管 terminal 清單核對後，依據實際驗證通過的 live 受管 terminals 以單一決定性規則建構目標佈局（滿編 6 terminals 時為三 tab；缺工具時降級省略缺失 leaf、空容器與空 tab；0 live 時中止不寫入空 space）：
  - **Tab 1（`① agents`）**：水平分割（`row`），左 `opencode`、右 `codex`，比例 `2:1`（`weight: 2.0` : `weight: 1.0`）。
  - **Tab 2（`② plugins+git`）**：垂直分割（`column`），上列與下方比例 `2:1`（`weight: 2.0` : `weight: 1.0`）；上列為水平分割（`row`），上左 `file-viewer`（`herdr-file-viewer`，標題 `tree`）、上右 `openspec`（`herdr-openspec`，標題 `openspec`），比例 `0.76:0.24`（`weight: 0.76` : `weight: 0.24`）；下方為 `git`（`git-igitt` / `git-igtii` / `git-graph`，標題 `git`）。
  - **Tab 3（`③ shell`）**：單一 pane `shell`（標題 `shell`）。
- **嚴格所有權、每輪 CAS 重驗與並存保護**：僅以明確 `managed_by == "init-workspace"` 搭配一致之正規化 `workspace_cwd`/`folder` 識別各 `cwd` 受管 space（絕不以 terminal 重疊推定接管手動 space）；於預檢、每輪 CAS（含衝突重試與再收斂）與最終讀回重驗文件完整型別、其他 spaces（含使用者手動 spaces 與其他 `cwd` 之受管 spaces）的 tiled/floating terminal 引用重疊、目標受管 ID（含 `root.id == tab.id` 共號例外外之非根唯一性）與所有保留資料之唯一性，以及目標受管 space 的最新授權狀態；保留所有其他 `cwd` 的受管 space（即使該舊 `cwd` 之 terminals 已全部離線，仍安全保留該歷史孤兒受管 space 並於 stderr 輸出明確提示供手動清理或重跑該 `cwd` 恢復）；若目標 `cwd` 已有唯一受管 space 則永遠原位替換更新（既有 `space.id` 合法且不碰撞則沿用，不合法或碰撞則於原位重配不碰撞 `sp<32hex>`），僅當目標 `cwd` 原無受管 space 時才於尾端新增並分配全新 `sp<32hex>`。
- **順序化 `herdr.*` labels、雙邊讀回驗證與冪等／重建語意**：
  - `hc run` 建立受管 terminals 時先帶 `herdr.seen=0` 與 `herdr.title=<pane-label>`（不預先帶 `herdr.space`/`herdr.tab`），待 `doc.set("herdr-app")` 成功（含第 8 次提交成功）後先核對目標 live 狀態與歸屬，再僅送出待修之 `herdr.space`、`herdr.tab`、`herdr.title`（並依 Rust `u64` 語法 `^\+?[0-9]+$` 原樣保留合法 `herdr.seen` 進度），以縮小與已開啟 `herdr-app` 自動領養機制的競態視窗；最後執行涵蓋文件結構、跨 space 重疊與目標 `--cwd` 完整受管 terminal 集合之雙邊讀回核對（純佈局／標籤漂移且 terminal 集合不變量仍成立時允許最多 1 輪有界再收斂，否則報「結果未驗證」並退出非零）。
  - 重複執行（無 `--reset`）且目標 `--cwd` 受管 space 與預期佈局、合法唯一 ID、權重與允許欄位完全吻合時跳過 `doc.set` 並保留既有 `space.id` 與 `tab.id`（不增加 version）；`--reset` 或結構／欄位偏移修復時僅針對目標 `--cwd` 換發全新 `tb<32hex>` IDs，使 `herdr-app` 與各本機／遠端 `hc-tui` 客戶端於重讀 `herdr-app` document 後避開舊 tab 層級覆寫並套用標準 tab 結構與權重（完全不更動其他 `cwd` 工作區的 IDs 與狀態）。
- **擴充 `--dry-run` 與文件**：更新 `--dry-run` 條件式預覽涵蓋 per-`cwd` 條件式目標名稱占位符（`<role>-<cwd_hash16>`，註明權威值於實際執行時由目標 Core 解析）、前置唯讀檢查、階段三 `doc.get`/`doc.set("herdr-app")` 與 `hc label`（維持零呼叫 `hc`、零鎖檔、零日誌寫入）；更新 `scripts/init-workspace.sh` 說明與 `README.md`（說明多工作區可重複執行於不同目錄並存）。

## Capabilities

### New Capabilities

（無新增 capability）

### Modified Capabilities

- `workspace-layout`: 擴充 `scripts/init-workspace.sh` 行為契約，新增前置唯讀 `herdr-app` document 能力／完整已知欄位型別／所有權與 TUI 可見上限預檢、階段三共享 `herdr-app` document（三 tab、降級樹、`size.weight` 權重與 pane 標題）CAS 寫入與雙邊讀回驗證、順序化 `herdr.*` labels 標記、冪等／重建 ID 語意，並對齊既有衝突預檢、`--on` 遠端機器、`--dry-run`、在途請求與錯誤／可觀測性契約。

## Impact

- **修改檔案**：
  - `scripts/init-workspace.sh`（核心實作：非阻塞有界 JSON-RPC `hc connect` 客戶端、前置唯讀預檢與 `herdr-app@3b155aa` 完整欄位驗證、決定性預期樹與嚴格結構／欄位比對、CAS 合併／對帳、順序化 `hc label` 與雙邊讀回驗證、更新 `--dry-run` 與 `usage()`）
  - `README.md`（補充 `hc-tui` 與 `herdr-app` 共用三 tab 佈局檢視與 `--reset` 還原說明）
- **不變更範圍**：
  - 不修改 `agent/Dockerfile`、`docker-bake.hcl` 或映像檔安裝清單（不在容器內安裝 `hc-tui` 或 `herdr-app`）。
  - 保留既有 CLI 參數介面（`--cwd`、`--on`、`--session`、`--reset`、`--force`、`--dry-run`、`--no-openspec-auto-open`、`--openspec-tasks-tab`）與既有互斥鎖／單調時鐘逾時／保護呼叫者機制。
- **外部協定相依**：依賴 `herdr-core`（實測 `hc 0.1.23`）既有的 `hc connect` 純文字 JSON-RPC（`hello`、`doc.get`、`doc.set`）與 `hc label`；對齊 `herdr-app`（`3b155aa`）與 `hc-tui`（`2004b71`）的共享文件、反序列化與 projection 規格。
