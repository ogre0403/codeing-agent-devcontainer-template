# Design

## Context

`scripts/init-workspace.sh` 目前以 Bash 入口搭配 `exec python3` 單進程編排器（持 FD 9 `fcntl.flock` 核心鎖、跨平台單調時鐘 `run_with_timeout`、嚴格 `hc 0.1.23` JSON schema 檢核、整組衝突預檢、兩階段清除/建立與分離式逾時對帳）管理目標 `(machine, session)` 上的受管背景 terminals（`opencode`、`codex`、`file-viewer`、`openspec`、`git`、`shell` 六種角色）。為支援於同一 `(machine, session)` 的多個工作目錄（例如先在 `folder_A`、再在 `folder_B`）各自建立並長期並存獨立的三 tab 工作區，須解除舊有「每個 `(machine, session)` 僅單一組裸名受管 terminals／切換 `--cwd` 需清除舊工作區」的限制，改以 per-`cwd` 決定性命名與 `workspace_cwd`/`role` labels 隔離各工作區。動機與變更範圍見 `proposal.md`，外部行為契約見 `specs/workspace-layout/spec.md`。

經核對固定版本的外部參考實作（`hc 0.1.23`、`herdr-app` commit `3b155aa`、`hc-tui` commit `2004b71`），確認以下關鍵約束：
- `herdr-core`（`hc 0.1.23`）未提供 `hc doc` CLI，但透過 `hc connect` 提供換行分隔純文字 JSON-RPC 2.0（`hello` 帶 `{"framed": false}`），宣告 `doc.get` 與 `doc.set`；實測 `doc.set` 版本衝突回傳 `error.code == -32000` 且 `error.data.kind == "conflict"`（其他錯誤亦使用 `-32000`，故衝突判定必須檢查 `error.data.kind`）。核心無獨立的遠端唯讀 `doc.set` 能力探測 RPC。
- `herdr-app@3b155aa`（`src/mirror.rs`、`src/layout.rs`、`src/mirror_sync.rs`、`src/window.rs`）與 `hc-tui@2004b71`（`crates/hc-tui/src/structure/reader.rs`、`crates/hc-tui/src/project.rs`、`crates/hc-tui/src/project_snapshot.rs`）皆讀取目標機器 `herdr-core` 內名為 `herdr-app` 的 JSON document：
  - `herdr-app` 的 `Document` 僅序列化 `spaces`；`SharedSpace`（`tabs: Vec<SharedTab>`）與 `SharedTab`（`root: Node`）具 `#[serde(flatten)] rest` 保留未知欄位；`Node` 具完整 serde 已知欄位型別（`id`、`cloned_from`、`options`、`Kind`、`size`、`min`/`max`、`hidden`、`title`、`background`、`border`、`radius`、`corners`、`shadow`、`padding`、`focus`、`Look` 展開欄位、`gap`、`divider`、`movable`/`closable`/`resizable`、`floating`、`titlebar`、`traffic_lights`、`preview`、`terminal_menu`、`link_handlers`、`toast`、`window_drag`/`window_blur`）且不保留任意未知鍵；各機器文件內 ID 與 `content.terminal` 皆不帶 `machine/` 前綴。
  - `hc-tui@2004b71` 的 `structure/reader.rs` 只掃描前 **1024** 個 spaces（`entries.iter().take(1024)`），共用單一 `used: BTreeSet<String>`（依出現順序對 tiled `content.terminal` 與 `floating[].content.terminal` 全域去重），且共用單一 `ids: BTreeSet<String>`（重複 `space.id` 的後續項目會被直接略過）。
  - `hc-tui` 的 `project.rs::layout_key(machine, id)` 格式為 `f"{len(m)}:{m}/{id}"`（`m = machine or ""`），其中 space 鍵為 `space:<len>:<sp_id>`、tab 鍵為 `space:<len>:<sp_id>/tab:<len>:<tb_id>`；`own.tabs` 以 tab 鍵覆寫分割樹與比例，`own.order`／`own.active`／`own.adoptions` 則以 space 鍵記錄排序、作用中 tab 與 space 自訂名稱。
  - `herdr-app` 的 `window.rs::reconcile()` 在 500ms 迴圈非同步讀取 `doc.get` 與處理 terminal `labels` 事件；`hc.rs` 解析 `herdr.seen` 使用 Rust `s.parse::<u64>()`（嚴格語法 `^\+?[0-9]+$` 且 `0..=2^64-1`，接受前導 `+` 但不接受空白或負號）。若 `herdr-app` 在載入最新 `doc` 前先觀測到帶 `herdr.space` 的 live terminal，背景工作 `start_adoptions()` 可先設下 `terminal.keep=true` 再重檢模型。

## Goals / Non-Goals

**Goals:**
- 在同一個 `(machine, session)` 支援多個於目標 Core 解析後之 canonical `--cwd` 工作區（如 `folder_A` 與 `folder_B`）並存，透過 per-`cwd` 決定性 `--name`（`<role>-<sha256(canonical_cwd)[:16]>`）與 `managed_by`/`role`/`workspace_cwd` labels 隔離各工作區的 terminals 與 `herdr-app` `SharedSpace`。
- 在執行任何 `kill`/`rm`/`run` 之前，先驗證本機閘道宣告 `doc.get`/`doc.set`、實際目標可執行 `doc.get("herdr-app")`、整份既有文件符合 `herdr-app@3b155aa` 完整已知解碼欄位型別、目標受管 space 索引落於 `hc-tui@2004b71` 前 1024 可見範圍且最終文件總 `spaces <= 1024`、目標所有權無歧義／矛盾、無跨 space 引用重疊（含將被清理之項目），且完全保留其他 `cwd` 的受管工作區與使用者手動 spaces。
- 以單一決定性預期佈局建構器驅動首次建立、工具缺失降級、冪等比對、偏移修復與 `--reset`，透過共用單調時鐘絕對截止時間的階段三流程完成版本化 CAS `doc.set("herdr-app")`（每輪重驗結構、授權與所有權）與最小變更鍵 `hc label`。
- 透過補標前核對與補標後雙邊讀回驗證（涵蓋文件完整已知欄位型別、跨 space 引用、受管 ID 依 `root.id == tab.id` 共號例外外對保留資料與內部非根唯一性、容量與 TUI 可見範圍及目標 `--cwd` 完整受管 terminal 集合）加上安全閘門控制之最多 1 輪有界再收斂，確保觀測當下兩側一致，絕不對外部併發漂移或逾時未收斂狀態誤報退出碼 0。

**Non-Goals:**
- 不在容器映像檔（`agent/Dockerfile` / `docker-bake.hcl`）安裝 `hc-tui` 或 `herdr-app`。
- 不依賴 `herdr-app do ...` CLI，亦不直接修改客戶端私有的 `hc-tui` document。
- 不修改 `herdr-app` 或 `herdr-core` 以提供跨 `doc` + `labels` 協定層原子交易（亦無法在 `herdr-app` 提前觀察 labels 時阻止其背景設下 `keep=true`）。
- 不保證編排進程本身遭 `SIGKILL` 時執行 cleanup 或取消遠端已在途操作。

## Decisions

### 決策 1：非阻塞有界 `hc connect` 純文字 JSON-RPC 客戶端與嚴格回應驗證

- **選擇**：在 Python 編排器實作 `HcRpcClient` context manager：
  - 以 `start_new_session=True`、`close_fds=True`（不繼承 FD 9 核心鎖）啟動 `[HC_BIN, "connect"]`（繼承 `HC_SESSION`），並對 `stdin`/`stdout`/`stderr` 全數設為非阻塞（`os.set_blocking(fd, False)`），以 `select.select` 驅動有界逐行讀寫（同步排空並擷取上限 64 KiB `stderr` 避免 pipe buffer 死鎖；單行回應上限 2 MiB；處理寫入背壓、半行卡住與提早 EOF）。
  - 每次呼叫皆受 `effective_end = min(hard_deadline, now + call_timeout)`（單次預設 5 秒；階段三共用同一個 `stage3_deadline = monotonic() + 20.0`）約束；一旦 `now >= effective_end` 不再發送新請求。正常結束或握手失敗時 `__exit__` 關閉 stdin，並以獨立於 RPC 期限之外的固定有界清理寬限（0.3 秒 `SIGTERM` → `SIGKILL` 至整個 process group + `wait()`）回收子程序。
  - **嚴格型別與邊界驗證**：
    - `is_strict_u64(v)`：`isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= (1 << 64) - 1`。
    - `hello`（`{"framed": false}`）必匹配 `id`、無 `error`，`result.methods` 必同時包含 `"doc.get"` 與 `"doc.set"`（證明本機閘道宣告支援）。
    - `doc.get` 回應必匹配 `id`、含 `"value"` 鍵且 `is_strict_u64(result["version"])`。
    - `doc.set` 成功回應必匹配 `id`、含 `"version"`、通過 `is_strict_u64(new_ver)` **且** `new_ver > base_version`（驗證版本確實前進）；失敗時**僅**以 `error.data.kind == "conflict"` 判定 CAS 衝突。

### 決策 2：`herdr-app@3b155aa` 完整已知解碼欄位型別驗證、前置唯讀預檢與前段閘門

- **完整解碼器對齊之 `validate_herdr_app_document(value)`（預檢、每輪 CAS 與最終讀回皆執行）**：
  - 完整驗證 `herdr-app@3b155aa`（`src/mirror.rs` + `src/layout.rs`）serde 反序列化會解讀之**所有已知欄位與巢狀型別**，嚴格區分「必填（不可缺鍵亦不可 `null`）」、「非 `Option` 帶 `#[serde(default)]`（缺鍵合法，**顯式 `null` 一律拒絕**）」與「`Option<T>`（缺鍵或顯式 `null` 皆合法，非 `null` 時嚴格核對 `T`）」三類語意（並於測試以實際 `herdr-app@3b155aa` serde decoder 正反 fixture 交叉對齊）：
    - 根與容器層（`mirror.rs`）：
      - `value` 必為 `None`（空文件）或 `dict`。
      - `Document.spaces`（非 `Option` 帶 default）：缺鍵合法，存在時必為 `list`（顯式 `null` 拒絕）。
      - `SharedSpace`（`#[serde(default)]`）：`id`、`name`、`folder`（非 `Option`，缺鍵合法、存在必為 `str`、**`null` 拒絕**）；`tabs`（非 `Option`，缺鍵合法、存在必為 `list`、**`null` 拒絕**）；其餘未知鍵由 `rest` 保留。
      - `SharedTab`：`id`、`name`（非 `Option`，缺鍵合法、存在必為 `str`、**`null` 拒絕**）；`root`（非 `Option` 帶 `empty_root` default，缺鍵合法、存在必通過 `validate_node(root, is_root=True, depth=0)`、**`null` 拒絕**）；其餘未知鍵由 `rest` 保留（其中 tab 級 `floating` 若存在則驗證結構以安全掃描引用）。
    - `validate_node(node, is_root, depth)`（`layout.rs::Node`，`depth <= 64`）：
      - 必為 `dict`。
      - **必填（`Kind` flatten，缺鍵與 `null` 皆拒絕）**：`type ∈ {"block", "row", "column", "stack"}`；`block` 必含非 `null` `content: Content`；`row`/`column`/`stack` 必含非 `null` `children: list[Node]`（各元素遞迴 `validate_node(..., is_root=False, depth+1)`）。
      - **非 `Option` 帶 `#[serde(default)]` 與自訂解碼例外（缺鍵合法，顯式 `null` 一律拒絕）**：
        - `id: str`、`hidden: bool`、`window_drag: bool`、`window_blur: bool`、`floating: list[Float]`、`link_handlers: list[str]`。
        - **`options`（自訂解碼例外：`deserialize_with = "read_options"` 直接呼叫 `deserialize_map`）**：缺鍵合法，**顯式 `null`（即使位於根節點）一律拒絕**；存在時必為 JSON 物件、僅允許於 `is_root == True`（子節點出現 `"options"` 鍵即拒絕，對齊 `layout.rs` line 552），鍵符合 `^[a-z_][a-z0-9_]*$` 且非 `__proto__`，每項為物件且含字串 `kind`（`switch`/`choice` 進一步驗證 `label`/`default`/`choices` 與 `set` 規則）。
      - **`Option<T>`（缺鍵或顯式 `null` 皆合法，非 `null` 時嚴格核對 `T`）**：
        - `size`：`{"px": finite_f32}` 或 `{"weight": finite_f32}`（內鍵必填非 `null`，排除 `bool`/`NaN`/`inf`）；
        - `min`、`max`、`radius`、`gap`：有限非布林數值；
        - `movable`、`closable`、`resizable`：`bool`；
        - `title`、`shadow`、`preview`、`terminal_menu`、`toast`：`str`；
        - `titlebar`：`"system"` 或 `"none"`；`traffic_lights`：`[finite_f32, finite_f32]`；
        - `cloned_from`：`{"name": str, "version": str}`（兩鍵必填非 `null`）；
        - `padding`：`finite_f32` 或 `[finite_f32, finite_f32]`；
        - `border`：`Line`（`width: f32`、`color: str` 均非 `Option` 帶 default → 缺鍵可、**`null` 拒**）；
        - `divider`：`Divider`（`width: f32`、`color: str` 非 `Option` → 缺鍵可、**`null` 拒**；`hover`/`active`: `Option<str>` → 可 `null`）；
        - `corners`：`block` 上非 `null` 拒；非 `null` 時 `radii: [4x finite >=0 f32]`、`outside: str` 皆必填非 `null`；
        - `background`：`str`、或 `{"gradient": [str, str], "angle"?: finite_f32}`（`angle` 非 `Option` → 缺鍵可、**`null` 拒**）、或 `{"image": str, "fit"?: "cover"|"contain"}`（`fit` 非 `Option` → 缺鍵可、**`null` 拒**）；
        - `focus`：`{"border"?: Option<Line>, "background"?: Option<str>}`；
        - `Look` 展開欄位：`theme`（`str` 或 `{"light": str, "dark": str}` 兩鍵必填非 `null`）、`colors`（`dict[str, str]`，值不可為 `null`）、`font`/`ui_font`（`str`）、`font_size`/`terminal_line_height`/`terminal_cell_width`/`terminal_scroll_speed`/`terminal_opacity`（有限非布林數值）、`font_weight`/`font_weight_bold`（非布林整數 `0..=65535`）、`terminal_padding`（`[finite_f32, finite_f32]`）；
        - `Stack` 專用：`active: Option<str>`、`header: Option<Header>`。
      - **巢狀子結構同樣嚴格區分非 `Option` 與 `Option`**：
        - `Float`：`id: str` 與 `content: Content` 必填非 `null`；`edge ∈ {"top","right","bottom","left"}`、`align ∈ {"start","center","end"}`、`hidden: bool` 皆非 `Option` 帶 default（缺鍵可、**`null` 拒**）；`peek: Option<f32>` 可 `null`。
        - `Header`：`content`（`str` 或 `{"mod": str, "props"?: any}`）必填非 `null`；`program_background: bool` 非 `Option`（缺鍵可、**`null` 拒**）；`reveal`/`position`: `Option<str>`、`height: Option<f32>` 可 `null`。
        - `PaneFrame`：`lone: bool` 非 `Option`（缺鍵可、**`null` 拒**）；其餘欄位皆 `Option<T>` 可 `null`。
        - `Content`：`{"terminal": str}`、`{"mod": str, "props"?: any}`、`{"tab"|"context": str, "pane"?: Option<PaneFrame>}`、`{"agent": str}`（核心識別鍵必填非 `null`）。
      - `SharedSpace` 與 `SharedTab` 之未知鍵依 `#[serde(flatten)] rest` 允許並保留；`Node` 未知鍵依 serde 預設寬容忽略（但對受管 `Node` 仍依決策 4 白名單要求修復）。
  - 凡任一保留或受管空間違反上述型別，預檢與每輪 CAS 均立即拒絕並中止退出非零，確保壞的保留 space 必於 `--reset` 清除前即阻擋。
- **前置唯讀預檢（早於任何 `kill`/`rm`/`run`）**：
  - 執行目標 Core 目錄與工具探測（`hc exec [--on <machine>] --cwd <raw_cwd>`，於目標 Core 以 `os.path.realpath(os.getcwd())` 解析 `.`、`..`、尾斜線、相對路徑與符號連結取得唯一 `canonical_cwd`；遠端預設禁止空白 `--cwd`，非存在目錄於此零變更前即中止）、本機 `hello` + 實際目標唯讀 `doc.get("herdr-app", on=MACHINE_OR_NONE)`（對遠端 `--on`，本機 `hello` 僅證閘道能力，實際遠端 `doc.get` 證實遠端可讀且非 `needs_update`/`needs_login`/`machine_unknown`/`unavailable`；遠端實際 `doc.set` 能力受限於核心無獨立唯讀寫入探測 RPC，於階段三驗證並如實報錯）。
  - 驗證文件完整型別、受管 space 所有權無重複與無矛盾、目標受管 space 索引 `< 1024` 且最終文件總 `spaces <= 1024`、既有保留受管 live terminals 及本次所有排入 `clear_queue` 的項目（含直接撞名衝突）皆無跨 space 引用重疊、目標同 `cwd` 受管 space 無未授權 `mod`/`floating`。
  - 階段三開始寫入時**永遠重讀最新 `doc.get("herdr-app")`** 作為 CAS 基底。
- **前段失敗進入階段三之閘門**：
  - 正常缺工具降級（`has_error == False`）：進入階段三發布決定性降級佈局，成功即退出 0。
  - 最終 terminal 快照一致性核對失敗：直接中止退出 1，不進入階段三。
  - 階段一／二有非致命部分失敗（`has_error == True` 且已驗證目標 `--cwd` live 清單一致、≥ 1 個）：仍同步佈局保持可用，但保留 `has_error = True` 最終輸出「未完整初始化」警告並以非零退出。
  - 目標 `--cwd` 有 0 個 live 受管 terminals：中止退出 1，絕不寫入 `tabs: []` 空 space。

### 決策 3：多工作區隔離、Per-`cwd` Terminal 命名、嚴格 Space 所有權與保留邊界

- **目標 Core 上之 Canonical `--cwd` 定義、原始區段保留錨定、無快取當輪重解析與改指基準偵測（含 Symlink 遷移與 `link/..` 改指攔截）**：
  - **步驟 1（保留原始區段之絕對路徑錨定與目錄／工具探測）**：
    - 在呼叫 `probe_core_tools` 前，先確定解讀相對 `--cwd` 的目標端基準目錄，將 `raw_cwd` 錨定為**完整保留全部原始區段（含 symlink、`.` 與 `..`，絕不呼叫 `normpath` 在 symlink 解析前詞法消去 `..`）之絕對路徑 `anchored_target_cwd`**：
      - **本機模式**：若 `raw_cwd` 已為 `/` 開頭，直接取 `anchored_target_cwd = raw_cwd`；若為相對路徑，取呼叫者目前工作目錄 `$PWD`（`os.getcwd()`）並直接以字串拼接 `anchored_target_cwd = base_dir.rstrip("/") + "/" + raw_cwd`（`base_dir == "/"` 時為 `"/" + raw_cwd`，不經 `normpath` 消去 `..`）。
      - **遠端 `--on <machine>` 模式**：若 `raw_cwd` 已為 `/` 開頭，直接取 `anchored_target_cwd = raw_cwd`；若 `raw_cwd` 為相對路徑（非 `/` 開頭，例如 `project`、`./link`、`link/..`、`link/../child`），先執行一次不帶 `--cwd` 的唯讀 `hc exec --on <machine> --timeout 5 -- python3 -c 'import os; print(os.getcwd())'` 取得遠端預設基準目錄 `base_dir`（不預先 `realpath`），再直接以字串拼接 `anchored_target_cwd = base_dir.rstrip("/") + "/" + raw_cwd`（`base_dir == "/"` 時為 `"/" + raw_cwd`，完整保留 `link/..` 等原始區段）。
    - 接著以 `--cwd <anchored_target_cwd>` 呼叫目標 Core 的 `probe_core_tools`（`hc exec [--on <machine>] --cwd <anchored_target_cwd>`），取得目標目錄之 `os.path.realpath(os.getcwd(), strict=True)` 並驗證 `stat.S_ISDIR` 作為唯一 `canonical_cwd`（若目標目錄不存在、非目錄或發生權限／迴圈錯誤則於零變更前中止），並以 `{anchored_target_cwd: ("existing_dir", canonical_cwd)}` 初始化變更偵測基準 `baseline_resolved_paths`。
  - **步驟 2（禁止跨輪快取、保留變更偵測基準之固定執行順序）**：
    - **絕不使用快取跳過重解析**：每次安全關鍵重讀（預檢、階段一逐筆清理前、階段三每輪 CAS 重試／再收斂、最終雙邊讀回）皆必須在**當輪**於目標 Core 重新解析 `anchored_target_cwd`（固定使用保留原始區段之絕對路徑而非未錨定之相對字串，確保與批次解析程序本身的工作目錄完全無關，且於目標 Core 按作業系統真實順序先解開 `link` 再處理 `..`！）與當輪出現之全部候選路徑（包括 `doc` 路徑與待清／觀測 terminal 之 `cwd` 與 `workspace_cwd`）。
    - **變更偵測基準 `baseline_resolved_paths`**：記錄各路徑 `p` 於首次觀測當輪解析到的 `(kind, resolved_p)` 僅作為**漂移偵測基準**（絕不用於跳過重解析）。在任何後續重讀輪次中，若 `anchored_target_cwd` 解析結果不再等於 `canonical_cwd`，或任何已記錄於 `baseline_resolved_paths` 的路徑當輪解析出不同的 `(kind, resolved_p)`（包含 `folder` 與 `workspace_cwd` 同為 `/link` 而 `/link` 從 `/A` 同步改指 `/B`、或相對 `link/..`／`/base/link/..` 中被保留的 `link` 改指導致 `anchored_target_cwd` 解析目標改變！），**一律採 fail-closed 立即停止／中止**；若遇首次出現的新路徑則驗證無 `unresolvable_error` 後補入基準。
    - 單輪內執行順序如下：
      1. 執行該輪資料讀取（`ls1`/`ls2`/`doc.get`，或階段一單筆清理前同時重讀 `doc.get("herdr-app")` 與對該待清 `address` 重新呼叫 `hc get <address> --json`）；
      2. 收集 `anchored_target_cwd` 及該輪讀取出現之全部候選路徑（`doc` 內受管 spaces 之 `folder`/`workspace_cwd`、`ls`/`get` 之 terminals `cwd` 與 `workspace_cwd`），於目標 Core 執行**當輪單次有界批次解析**（在階段三受 `stage3_deadline` 約束，階段一前重查共用有界期限）並對照 `baseline_resolved_paths` 檢查改指；
      3. 在預檢／CAS／終驗輪次中，依下方規則對候選記錄補查 `hc get <address> --json`；
      4. 若該輪 `hc get` 傳回當輪尚未解析之新 `workspace_cwd` 字串，立即於該輪剩餘期限內補解析、對照 `baseline_resolved_paths` 檢查改指後再做所有權分類。
  - **基於 `errno` 之嚴格路徑分類與矛盾判斷順序**：
    - 在目標 Core 對每個非空候選路徑 `p` 執行 `os.path.realpath(p, strict=True)` 後緊接 `os.stat(resolved_p)`（並檢核 `stat.S_ISDIR(st.st_mode)`），依下列順序明確分類（絕不以寬鬆 `os.path.exists`／非 strict `realpath` 將權限或迴圈錯誤折為 False）：
      1. 若擲出 `FileNotFoundError`（`errno.ENOENT`，含懸空 symlink）→ 分類為 `nonexistent`（不存在之歷史孤兒路徑，保留 `norm_cwd(p)` 僅供與 `canonical_cwd` 判為不相等，絕不誤歸屬為 `canonical_cwd`）。
      2. 若擲出 `PermissionError`（`EACCES`/`EPERM`）、`ELOOP`（symlink 迴圈）、`NotADirectoryError`（`ENOTDIR`）、`not stat.S_ISDIR`（一般檔案／socket／裝置檔）或任何其他 `OSError`／查詢逾時 → 分類為 `unresolvable_error` 並**一律 fail-closed 拒絕中止**。
      3. 若成功取得 `resolved(p)` 且為目錄 → 分類為 `existing_dir`。
    - **兩值可比較之實體矛盾規則**：僅當同一受管 terminal 之 `cwd` 與 `workspace_cwd`（或同一受管 space 之 `folder` 與 `workspace_cwd`）**兩者皆非空且各自解析為 `existing_dir`** 時比較其 `resolved` 值；若兩者指向不同目錄（`resolved(cwd) != resolved(workspace_cwd)` 或 `resolved(folder) != resolved(workspace_cwd)`），**一律在所有模式下（含 `--reset --force`）採 fail-closed 拒絕中止**。若受管 terminal 缺 `workspace_cwd` 鍵或為空字串 `""`，不進入兩值實體比較，而是轉入下方「缺／空 `workspace_cwd` 損毀記錄」分支依順序判定；若受管 space 兩路徑之一不存在而另一存在，亦依既有 `resolved_or_norm` 不相等視為矛盾中止。
    - 藉此，舊版經 symlink（例如 `/link/project -> /real/project`）建立的同實體工作區 terminals 與 space 可在重跑時正確對應至 `canonical_cwd`（無 `--reset` 時續用同實體 live terminals 並保留／原位同步 space；`--reset` 時遷移為 `<role>-<hash16>` 與 `canonical_cwd`），且預檢後、階段一逐筆清理前（即使 terminal 路徑未出現於任何 space 中！）或 CAS 重試期間任何 symlink 改指（含雙欄位共用同一 `/link` 同步改指）皆能即時被偵測並 fail-closed 攔截。
- **Per-`cwd` 決定性命名與非原子雙查詢快照合併（預檢、階段三每輪與終驗皆共用）**：
  - `hc run --name` 要求在同一個 `(machine, session)` 的 live terminals 間唯一（1–32 字元 `[a-z0-9_-]`）。每個角色使用 `target_name(role, canonical_cwd) = f"{role}-{sha256(canonical_cwd.encode('utf-8')).hexdigest()[:16]}"`（64-bit 摘要，最長 28 字元，如 `file-viewer-0123456789abcdef`），並附上 `managed_by=init-workspace`、`role=<role>`、`workspace_cwd=<canonical_cwd>` labels。此設計承認有限摘要仍存在理論撞名機率，不依賴目錄 basename，且於真撞名時採 fail-closed 保護（見下述）。
  - **雙查詢合併、對稱差集、交集標籤相容與 `hc get` 補查演算法**：
    1. 依序呼叫 `ls1 = hc ls --all --json` 與 `ls2 = hc ls --all --label managed_by=init-workspace --json`，驗證兩者皆回傳 `hidden_finished == 0`；建立目標範圍內之 `by_addr1` 與 `by_addr2`。
    2. **集合與交集核對**：檢查對稱差集異常 `by_addr2 - by_addr1`（出現在受管篩選清單卻未出現在完整清單代表兩次查詢間發生建立或刪除）、`by_addr1 - by_addr2` 中任何 `ls1` 已攜帶 `labels.managed_by == "init-workspace"` 者（代表查詢期間移除該標籤），以及交集 `by_addr1 ∩ by_addr2` 中 `state`、`name`、`cwd` 與（兩者若皆帶 `labels` 時）`labels` 是否一致；任一異常即觸發最多 1 次有界重查，重查後仍異常則 fail-closed 中止（絕不保留過時聯集）。
    3. **強制 `hc get` 補查與標籤驗證**：先完成當輪上述批次 `resolved(cwd)` 解析後，對所有屬於下列任一集合且需補查或驗證權威 labels 之記錄呼叫 `hc get <address> --json`：(a) `by_addr2` 全部候選；(b) `by_addr1` 中 `labels.managed_by == "init-workspace"` 者；(c) `name in target_names | MANAGED_NAMES` 者；(d) `resolved(cwd) == canonical_cwd` 者（含 `by_addr1 - by_addr2` 之任意名稱同 `cwd` 記錄）。確認 `get` 與 `ls1`/`ls2` 之 `state`/`name`/`cwd` 一致，確認 `addr in by_addr2` 之 `get["labels"].get("managed_by") == "init-workspace"`，且若 `addr in by_addr1 - by_addr2` 卻在 `get` 顯示 `managed_by == "init-workspace"`（查詢期間標籤剛被加上）亦觸發最多 1 次有界重查否則 fail-closed 中止。（若 `ls1` 未附帶 `labels`，非 `target_names | MANAGED_NAMES` 且 `resolved(cwd) != canonical_cwd` 之 `ls1 - ls2` 項目不逐筆展開，僅依上述集合補查並維持有界觀測。）
    4. 誠實邊界：上述為多查詢有界觀測與一貫性核對，不宣稱跨系統原子快照隔離。
  - **預檢分類與隔離原則（明確區分「缺 `role` 鍵」與「空字串 `role=""`」及實體矛盾前提）**：
    - **同 `cwd` 合格受管 terminal**：`managed_by == "init-workspace"`、`"role" in labels` 且 `labels["role"] in ROLES`（且若名稱可解析出角色亦須與 `labels["role"]` 一致）、`workspace_cwd` 非空且 `resolved(workspace_cwd) == canonical_cwd`，且 `resolved(cwd) == canonical_cwd`（含新制 `<role>-<hash16>` 與舊版裸名／symlink 舊路徑同實體記錄）。正常重跑續用（`kept_live`），`finished` 記錄於階段一 `hc rm` 清理後重建為 `<role>-<hash16>`；`--reset` 則重建為 `<role>-<hash16>`（受保護呼叫者／缺工具／保留引用除外）。
    - **同 `cwd` 實體矛盾記錄（永遠 Fail-Closed）**：任一具 `managed_by == "init-workspace"` 之 terminal，若其 `cwd` 與 `workspace_cwd` **皆非空且各自解析為 `existing_dir`** 且 `resolved(cwd) != resolved(workspace_cwd)`（即使角色可辨識且在 `--reset --force` 下），**一律 fail-closed 拒絕中止**。
    - **同 `cwd` 可確證損毀／重複記錄（無實體矛盾、不限 `name`）**：具 `managed_by == "init-workspace"`，且滿足「`workspace_cwd` 與 `cwd` 皆非空並皆解析為 `canonical_cwd`，但缺 `role` 鍵、空字串 `role=""`、非法 `role` 或同 `(canonical_cwd, role)` 重複 `live`」或「缺／空 `workspace_cwd` 且 `cwd` 解析為 `canonical_cwd`」：
      - 未帶 `--reset --force`：於預檢零變更前中止。
      - 帶 `--reset --force`：依嚴格雙證據規則判定角色——**空字串 `role=""` 視同無效顯式值（絕不視同缺失）**：(1) 若 `"role" in labels` 且 `labels["role"] not in ROLES`（含 `role=""` 或 `role="bad"`）→ **一律 fail-closed 拒絕**；(2) 若 `"role" in labels`（合法）且名稱亦可解析出角色但兩者指向**不同**角色 → **一律 fail-closed 拒絕**；(3) 若 `"role" not in labels`（真正缺鍵）且名稱亦無法唯一辨識為 6 角色之一 → **一律 fail-closed 拒絕**；(4) 僅當無無效顯式 `role`、所有現存角色證據一致且唯一辨識出單一目標角色（亦即合法 `role` label，或真正缺 `role` 鍵但名稱為有效 `<role>-<hash16>`/`<role>`）、目標工具存在、非受保護呼叫者、且未遭任何保留 space 引用時，方可排入 `clear_queue`。
    - **其他 `cwd` 受管 terminal（含強制 hash 碰撞保護）**：具 `managed_by == "init-workspace"` 且 `workspace_cwd` 非空、`resolved(workspace_cwd) != canonical_cwd`：
      - 未佔用 `target_names`：完整略過並保留，任何模式均不碰觸。
      - 萬一因有限摘要碰撞佔用了 `target_names`：視為**其他健康工作區真撞名**，**即使帶 `--reset --force` 亦採 fail-closed 拒絕清除並中止**，絕不殺掉其他 `cwd` 的受管 terminal。
    - **無法確證歸屬之受管記錄**：具 `managed_by == "init-workspace"` 卻既無有效 `workspace_cwd` 亦無法確證等於 `canonical_cwd`（含 `cwd` 為 `ENOENT`）：**一律 fail-closed 拒絕中止**（即使 `--reset --force` 亦同）。
    - **非受管直接撞名衝突（`managed_by != "init-workspace"` 且佔用 `target_names`）**：
      - 未帶 `--reset --force`：於預檢中止。
      - 帶 `--reset --force`：僅當「非受保護呼叫者」、「對應角色目標工具存在」且「未被任何保留 space（tiled 或 floating）引用」時，允許排入 `clear_queue` 清除後重建；否則零變更中止。
- **並發鎖粒度與邊界**：
  - 鎖鍵編碼為 `local:<EFFECTIVE_SESSION>` 或 `remote:<EFFECTIVE_SESSION>:<MACHINE>`（結合入口 `HC_SESSION` 與目標別名），確保同 client 使用相同入口 session 與目標鍵對 `folder_A` 與 `folder_B` 的併發執行由 FD 9 `fcntl.flock` 序列化。
  - 明確邊界：本機 `flock` 不保證跨 client 並發互斥，亦不保證不同 `--on` 別名或指回本機的遠端別名間之本機鎖互斥；**對 `herdr-app` 文件層依賴階段三 CAS `conflict` 重試收斂，而對於預檢與 `hc kill` 之間由其他別名／client 併發寫入保留 space 引用、改動待清 terminal 屬性／標籤或改指 symlink 之非原子 TOCTOU 視窗，腳本在階段一每筆 `clear_terminal_item` 執行前皆同時重讀最新 `doc.get("herdr-app")`、重新呼叫 `hc get <address> --json` 核對該待清 terminal 狀態／名稱／labels，並當輪重新於目標 Core 解析該文件所有路徑、該待清 terminal 之 `cwd`/`workspace_cwd` 及固定錨定後之 `anchored_target_cwd`（比對 `baseline_resolved_paths`）：若於第 N 筆前發現新增保留引用、terminal 資格變更或路徑異常／改指，立即停止後續清理且不進入階段二／三，退出非零並於 stderr 明確回報已清理項目與保留項目（不宣稱回滾已清理項目），惟受限於核心缺乏跨文件＋terminal 原子交易，跨別名併發於「重查後、kill 前」瞬間插入引用或改指的極端視窗無法 100% 絕對排除**。
- **嚴格所有權判定（零 terminal 重疊推定）**：
  - 僅 `space.get("managed_by") == "init-workspace"` 的 space 為受管 space。
  - 標記矛盾檢核：若任一受管 space 同時具有非空 `workspace_cwd`（字串）與非空 `folder`（字串），且 `resolved_or_norm(workspace_cwd) != resolved_or_norm(folder)` → 視為標記矛盾之受損受管 space，於預檢與每輪 CAS 直接拒絕並中止退出非零。
  - 受管 space 之歸屬目錄為 `resolved_or_norm(workspace_cwd or folder)`；若同 `canonical_cwd` 匹配 `> 1` 個受管 space → 歧義中止退出非零。
  - 絕不因非受管 space 含有受管 terminal 而推定接管該手動 space。
- **其他 `cwd` 受管 Space 完整保留與孤兒歷史提示（不自動刪除其他 `cwd` Space）**：
  - 在多工作區並存模型下，切換至 `folder_B`（無論是否帶 `--reset` / `--reset --force`）**絕不自動刪除**任何其他 `cwd`（例如 `folder_A`）的受管 space；所有非 `target_space` 之 `spaces`（包含手動 spaces 與其他 `cwd` 受管 spaces）皆納入 `retained_spaces` 並完整保留其順序、IDs、terminals 與擴充欄位。
  - 對目前目標 `canonical_cwd` 受管 space，每輪重驗是否遭另一 client 併發新增 `mod`/`floating`：未帶 `--reset --force` 時立即拒絕覆寫並退出非零；帶 `--reset --force` 時輸出警告方才原位重建目標受管 tabs。
  - 若偵測到其他 `cwd` 存在「`managed_by == "init-workspace"` 且其引用之 terminals 全數已不在目前 live 清單」之孤兒歷史受管 space（例如使用者手動關閉該工作區 terminals 或主機重啟後尚未重跑該 `cwd`），安全保留該 space 並於 stderr 輸出明確提示（列出 `space.id` 與 `cwd`，告知可於客戶端手動移除或對該 `cwd` 重新執行恢復）。
- **目標 `space.id` 與原位替換優先規則（防重複所有權）**：
  - 若目標 `canonical_cwd` 已存在唯一同 `cwd` 受管 space（`target_idx is not None`）：**永遠於 `spaces[target_idx]` 原位替換更新**（保留原陣列位置與 `SharedSpace` 未知欄位，絕不在尾端新增第二筆同 `cwd` space）；若其既有 `space.id` 合法（`^sp[0-9a-f]{32}$`）且不與 `reserved_ids` 碰撞則沿用，若不合法或碰撞則於原位重新分配不碰撞的全新 `sp<32hex>` ID（並輸出警告至 stderr）。
  - 僅當目標 `canonical_cwd` 原無受管 space（`target_idx is None`）時，才附加於 `spaces` 尾端並分配不與 `reserved_ids` 碰撞的全新 `sp<32hex>` ID。
- **跨 Space 引用重疊、保留 ID 碰撞邊界與容量上限（`<= 1024`）**：
  - `collect_space_terminals(space)` 遞迴收集 `tab.root` 內所有 tiled `content.terminal`、節點 `floating[].content.terminal` 與 tab 級 `floating[]`。
  - **雙重引用保護**：檢查 `retained_spaces` 不可引用任何 `kept_live_local_ids`，**且**預檢及階段一每筆清理前亦檢查最新 `retained_spaces` 不可引用任何排入 `clear_queue` 的 terminal（包含 `--reset` 與 `--reset --force` 欲清除之目標 `--name` 非受管衝突或同 `cwd` 記錄），避免清除後破壞使用者手動 space 或其他 `cwd` space。
  - `collect_space_ids(space)` 遞迴收集所有保留 space（手動 spaces 與其他 `cwd` 受管 spaces）的 `space.id`、`tab.id`、樹節點 `id` 與 `floating[].id` 成為 `reserved_ids`。
  - **ID 碰撞契約界定**：每個受管 tab 之 `root.id == tab.id`（結構性共號規則）；除此例外外，腳本嚴格保證**目標受管 space 的 `space.id`、各 `tab.id` 與所有非根節點（`s`/`p`）ID 彼此唯一，且全部目標 ID（含 `space.id`、`tab.id` 與所有節點 ID）皆不與 `reserved_ids` 碰撞**；若兩個非受管手動 space 之間原本就存在重複 ID，腳本於預檢與終驗記錄明確警告提示使用者，但不修改非受管 space 亦不因此使受管 space 終驗失敗。
  - **TUI 掃描上限與整份文件空間容量（`< 1024` 索引 & `<= 1024` 總數）**：保留既有同 `cwd` 受管 space 於原陣列位置（新目標受管 space 附加於尾端，不重排使用者既有非受管或其他 `cwd` spaces）；於預檢、每輪 CAS 與終驗同時驗證 `final_managed_idx < 1024`（`hc-tui@2004b71` `entries.iter().take(1024)` 可見視窗）**與**最終 `len(final_spaces) <= 1024`（防目標位於前段但文件總數已達 1025 筆時超出容量或導致後續 space 被 TUI 略過），任一超限即拒絕並中止退出非零。
- **未知欄位保留與非標準受管內容邊界**：
  - 單次腳本 CAS 保留：(1) 文件頂層除 `spaces` 外之既有擴充鍵（註：`herdr-app@3b155aa` `Mirror::Document` 僅序列化 `spaces`，GUI 下次寫回會捨棄頂層自訂鍵）；(2) 所有非受管 spaces 與其他 `cwd` 受管 spaces 之原順序與完整內容；(3) 目標同 `cwd` 受管 space 之 `SharedSpace` 層級未知鍵；(4) 重建同 `cwd` 受管 tab 時，同名受管 tab 之非保留擴充鍵（除 `id`/`name`/`root`/`floating` 外）。重建後目標受管 `node` 節點僅輸出標準 canonical 欄位，不遷移舊 node 級未知鍵。

### 決策 4：單一決定性預期佈局建構器、明確允許欄位白名單與 `hc-tui` 覆寫邊界

- **單一純函數 `build_expected_tabs(live_by_role)`**（首次、降級、冪等、修復與 `--reset` 共用）：
  - Tab 1（`① agents`）：`opencode` (`title="opencode"`, `weight=2.0`) + `codex` (`title="codex"`, `weight=1.0`)；單項則 `row` 包單 block（無 `size`）；皆缺省略。
  - Tab 2（`② plugins+git`）：上列 `file-viewer` (`title="tree"`, `weight=0.76`) + `openspec` (`title="openspec"`, `weight=0.24`)，下方 `git` (`title="git"`, `weight=1.0`)；上下皆在則 `column`（上列 `weight=2.0`、下方 `weight=1.0`，上列單項直接作為 `column` 子節點附 `weight=2.0`）；僅上列則 `row`；僅下方則 `row` 包單 block（無 `size`）；皆缺省略。
  - Tab 3（`③ shell`）：`shell` (`title="shell"`) 於 `row` 根（無 `size`）；缺則省略。
- **明確允許鍵與預設等價值白名單（用於嚴格冪等判定，`not RESET`）**：
  - 受管 space 屬性：`id` 合法 `^sp[0-9a-f]{32}$`、索引 `< 1024` 且總 `spaces <= 1024`、不在 `reserved_ids`、`name == ""`、`folder == TARGET_CWD`、`workspace_cwd == TARGET_CWD`（皆要求目標 Core canonical 相等）、`managed_by == "init-workspace"`。
  - 受管 ID 唯一性：所有 `tab.id` 符 `^tb[0-9a-f]{32}$`、所有節點 `id` 非空字串、每 tab `root.id == tab.id`（結構性共號規則）；除此例外外，`space.id`、各 `tab.id` 與所有非根節點（`s`/`p`）ID 彼此唯一且全部皆不與 `reserved_ids` 碰撞。
  - 受管 tab 不可含非空 `floating`（空陣列或省略視為等價）。
  - 受管 `row`/`column` 容器節點僅允許鍵：`{"id", "type", "children"}` +（僅非 root 且多子節點父層下必含）`"size": {"weight": <finite positive non-bool within <= 1e-3>}` + 預設等價選用鍵 `"hidden": False`、`"floating": []`。
  - 受管 `block` 葉節點僅允許鍵：`{"id", "type", "content", "title"}`（`content` 僅含 `{"terminal": <local_id>}`、`title == expected_title`）+（僅多子節點父層下必含）`"size": {"weight": <...>}` + 預設等價選用鍵 `"hidden": False`、`"floating": []`。
  - 凡出現白名單以外任何 `Node` 視覺／約束鍵（如 `min`/`max`/`gap`/`padding`/`divider`/`background`/`border`/`radius`/`corners`/`shadow`/`focus`/`options`/`movable`/`closable`/`resizable`/`size.px`/`hidden: True`/非空 `floating`）皆視為佈局漂移並觸發修復。
- **換發新 `tb<32hex>` ID 之邊界**：
  - `--reset` 或漂移修復時為所有受管 tab 分配新 `tb<32hex>`（及新 `s`/`p` IDs）。對本機與遠端 `hc-tui`，在客戶端重讀更新後的 `herdr-app` document（經 `doc` 事件或重連）後，新 tab 鍵 `<len(m)>:<m>/space:<len>:<sp>/tab:<len>:<tb>` 避開舊 `own.tabs` 覆寫並按 `herdr-app` 順序呈現（同 `cwd` 保留 `sp<32hex>` 時保留 `own.adoptions` 等 space 級設定）。無 `--reset` 且文件本身吻合時跳過寫入，保留客戶端私有覆寫與 focus/zoom。

### 決策 5：階段三共用截止時間、第 8 次成功語意、Rust u64 `herdr.seen` 與安全閘門再收斂

- **單一階段三絕對截止時間與共用提交預算**：
  - 進入階段三即鎖定 `stage3_deadline = time.monotonic() + 20.0`（可由環境變數覆寫供測試），以及跨初送、CAS `conflict` 重試與最多 1 輪有界再收斂共用之 `commit_attempts_used`（上限 8 次，即允許第 1 至第 8 次提交）。
  - 階段三內**所有** `HcRpcClient` 呼叫與外部 `hc ls`/`hc get`/`hc label` 均傳入 `hard_deadline=stage3_deadline`（單次上限 5 秒），截止後絕不啟動新外部命令；`HcRpcClient.__exit__` 保留獨立的 0.3 秒進程回收寬限。
  - **第 8 次提交成功語意**：只要本次 `doc.set` 屬第 `<= 8` 次嘗試並成功（含第 8 次逾時但 `doc.get` 對帳確認 `new_ver > base_version` 且內容吻合），皆**正常進入補標與最終雙邊讀回**；僅當發起前 `commit_attempts_used >= 8`（需要發起第 9 次提交）時，才報配額耗盡並立即中止退出非零！
- **順序化寫入與對帳**：
  1. 階段二 `hc run` 帶 `--name <role>-<cwd_hash16>` 與 `managed_by=init-workspace`、`role`、`workspace_cwd`、`herdr.seen=0`、`herdr.title=<pane-label>`（不帶 `herdr.space`/`herdr.tab`）。
  2. 階段三 CAS 迴圈：每輪（含衝突重試）以相同雙查詢合併與一致性規則重查最新目標 `--cwd` live 受管 terminals 與重讀 `doc.get("herdr-app")` → 驗證完整已知欄位型別、所有權與保留邊界、目標受管授權、索引 `< 1024`／總數 `<= 1024` 與跨 space 重疊 → 建構預期樹 → 若 `not RESET` 且嚴格冪等吻合則跳過 `doc.set`，否則檢查 `commit_attempts_used < 8` 後遞增計數並執行 `doc.set`：
     - 成功：驗證 `is_strict_u64(new_ver) and new_ver > base_version`，跳出 CAS 迴圈進入補標（即使這是第 8 次！）。
     - `error.data.kind == "conflict"`：若 `commit_attempts_used < 8` 且 `monotonic() < stage3_deadline`，續行下一輪；否則報配額耗盡／逾時退出非零。
     - `doc.set` 本機逾時（唯一可對帳逾時例外）：**絕不盲目重送**，立即在剩餘 `stage3_deadline` 內執行唯讀 `doc.get("herdr-app")`，僅當 `new_ver > base_version` 且觀測到目標受管 space 精確吻合本次預期內容（確認已處於等價收斂結果，並不宣稱因果證明必為本請求寫入）時判可續行跳出進入補標（即使這是第 8 次！），否則立即中止報「結果未驗證」退出非零。
     - 任一其他錯誤／其他 RPC 逾時／期限耗盡：立即中止退出非零。
  3. 補標前核對與最小變更 `hc label`：
     - 補標前確認目標 `(space_id, tab_id)` 對應最新確認之文件版本且各完整 `address` 仍 live 並歸屬目標 `cwd` 受管。
     - 定義純字串比較之 `is_valid_herdr_seen(val)`（完全避免呼叫 `int(val)`，不受 Python 3.11+ `int_max_str_digits` 位數上限影響且對任意長度前導零不拋例外，與 pinned `herdr-app@3b155aa` Rust `s.parse::<u64>()` 100% 等價）：移除可選單一前導 `'+'` 後驗證非空且全為 ASCII 數字 `'0'..'9'`，再去除前導 `'0'`（全零正規化為 `"0"`），以長度 `< 20` 或（長度 `== 20` 且字典序 `<= "18446744073709551615"`）判定合法。
     - 針對目標 `--cwd` 每筆 live 受管 terminal 組裝**僅含待變更鍵**的清單：`herdr.space`、`herdr.tab`、`herdr.title` 僅於不符時寫入；`herdr.seen` 通過 `is_valid_herdr_seen` 則**絕不傳送該鍵**，僅於缺失、空白或未通過時記錄警告並送 `herdr.seen=0`。
     - 若任一 `hc label` 失敗或逾時（124），以 `hc get <address> --json` 讀回對帳（驗證仍為 live 受管且所有待變更鍵皆已生效）；未生效者標記 `has_error = True` 並續查其餘 terminals。
  4. **最終雙邊讀回驗證與安全閘門再收斂**：
     - 同時讀回最新 `doc.get("herdr-app")`（重驗完整已知欄位型別、受管 space 所有權、目標空間索引 `< 1024` 且總 `spaces <= 1024`、受管 ID 依 `root.id == tab.id` 共號例外外非根唯一且不與 `reserved_ids` 碰撞、跨 space 引用無重疊、預期樹與權重）與最新 `hc ls` 合併快照（沿用同一個雙查詢合併／`hc get` 補查與交集一致規則，重驗 `hidden_finished == 0`、目標 `--cwd` 完整受管 terminal 集合一致性、每筆目標 live 受管 terminal 之 `herdr.space`/`herdr.tab`/`herdr.title` 吻合觀測文件且 `herdr.seen` 通過 `is_valid_herdr_seen`）。
     - 若僅偵測到純佈局／標籤漂移，**且**全部目標 terminal 集合不變量、授權與無衝突前提成立、且仍在 `stage3_deadline` 內（若需寫入文件亦須 `commit_attempts_used < 8`），允許執行**最多 1 輪**有界再收斂後再做雙邊讀回；若任一不變量或授權失效、需第 9 次提交或再收斂後仍不一致，禁止續試，輸出「結果未驗證」並以非零退出。
     - 成功語意：退出碼 0 代表最終兩次獨立讀回觀測當下，文件與目標 `--cwd` 受管 terminal 集合／labels 皆一致通過檢核（非跨系統原子快照隔離；後續或觀測後才到達之寫入仍可能改變狀態）。

## Risks / Trade-offs

- **[Risk] 已開啟的 `herdr-app` 在 `doc.set` 與 `hc label` 之間尚未完成非同步 `doc.get`，先觀測到新 labels 並觸發 `start_adoptions()` 設下 `terminal.keep=true`** → Mitigation：先 `doc.set` 再 `hc label` 縮小視窗，並以雙邊讀回＋安全閘門有界再收斂確保文件與標籤最終收斂或明確回報未驗證；誠實記錄 `keep=true` 副作用在現行客戶端架構下無法由腳本單方面完全阻止。
- **[Risk] `hc label` 無條件寫入下，若快照觀測到無效 `herdr.seen` 但 GUI 恰好在補標前改寫為有效值，補寫 `herdr.seen=0` 可能覆寫該次進度** → Mitigation：僅對快照觀測無效或缺失者送出 `herdr.seen=0`（合法值絕不重送）；該極端視窗的後果僅為該 agent 暫時顯示未讀 `done`，下次檢視即由客戶端推高，不造成資料遺失。
- **[Risk] 兩個獨立讀回（`doc.get` 與兩次 `hc ls` 合併快照）本身不具跨層原子快照隔離** → Mitigation：雙查詢合併驗證交集與 `hc get` 補查，最終讀回涵蓋目標集合與跨 space 衝突檢查；若讀回後仍有跨 client 或晚到在途寫入生效，後續重跑取鎖後依最新狀態偵測並收斂。
- **[Risk] 遠端 `--on` 核心缺乏唯讀 `doc.set` 能力探測 RPC** → Mitigation：前置預檢透過本機 `hello` + 遠端 `doc.get` 攔截絕大多數版本過舊、未登入、未連線與損毀文件問題；階段三實際 `doc.set` 失敗亦如實報錯退出非零。
- **[Risk] `herdr-app@3b155aa` GUI 寫回 `herdr-app` document 時不保留頂層自訂欄位** → Mitigation：腳本自身於單次 CAS 仍保留既有頂層欄位，並明確區分腳本保留契約與 GUI 往返契約。
- **[Risk] 編排進程自身遭 `SIGKILL` 終止或於階段一清除後、CAS 前中斷，或長期累積多個歷史工作區接近 1024 spaces 上限** → Mitigation：核心立即釋放 FD 9 `flock` 鎖；重跑僅依最新狀態重整目標 `--cwd` 而絕不誤刪其他 `cwd` 受管 space，並於偵測到已無 live terminal 之孤兒歷史受管 space 時輸出明確提示，供使用者手動清理或重跑該 `cwd` 恢復。

## Migration Plan

1. 修改 `scripts/init-workspace.sh`，依上述決策實作 `HcRpcClient`、目標 Core 上 `canonical_cwd` 解析、per-`cwd` 決定性 terminal 命名（`<role>-<hash16>`）與非原子雙查詢合併／label 歸屬辨識（支援 `folder_A` 與 `folder_B` 多工作區並存及舊裸名同 `cwd` 續用／`--reset` 遷移，真跨 `cwd` hash 撞名採 fail-closed）、完整對齊 `herdr-app@3b155aa` 之欄位型別驗證、前置唯讀預檢、決定性預期樹與白名單比對、原位 `space.id` 替換、孤兒歷史提示、`hc-tui` 1024 索引與總空間 `<= 1024` 上限檢核、階段三共用截止時間與第 8 次成功語意、Rust u64 等價 `herdr.seen` 保留、以及雙邊讀回安全再收斂，並更新 `--dry-run`、註解與 `usage()`。
2. 更新 `README.md` 補充透過 `hc-tui` 與 `herdr-app` 檢視三 tab 佈局、同一 Core 多目錄並存執行方式及 `--reset` 還原說明。
3. 在隔離暫存環境完成固定版本（`hc 0.1.23`、`herdr-app@3b155aa`、`hc-tui@2004b71`）之單元測試、decoder 正反 fixture 對齊、本機端對端多工作區並存測試（`folder_A` + `folder_B` + 同 basename `/a/app` & `/b/app` + 相對路徑／符號連結 + 強制 hash 碰撞 + 兩次 `ls` 競態）、真實雙 core `--on`（獨立遠端 `--session` 與不同別名）整合測試、客戶端 reader/projection 互通驗證、延遲在途操作與既有關鍵回歸測試。
4. 回滾策略：`git checkout HEAD -- scripts/init-workspace.sh README.md` 即可回復至既有實作。
