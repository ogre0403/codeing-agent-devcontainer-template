# Tasks

## 1. 現況盤點與可重現基線

- [x] 1.1 在本地解壓 `git-igitt v0.2.1` 原始碼（`docker-bake.hcl:GIT_IGITT_VERSION=0.2.1`），套用現有 `patch/git-igitt-delta.patch` 後 `cargo build --release --locked --features git2/vendored-libgit2` 可成功，並記錄現有 5 處 `UNDERLINED` 與 `App::new show_branches: false` 的精確行號與檔案，驗證方式：`grep -n UNDERLINED src/ui.rs` 回傳 5 筆且 `grep -n show_branches src/app.rs` 顯示預設 `false`
- [x] 1.2 驗證現有 delta 功能基線：在 `git-igitt` 中開啟含 `delta` 的環境，進入全螢幕 Diff（`Tab`），確認標題含 `[delta]` 且 `ensure_delta_diff` 可被觸發，`delta --version` 可執行，驗證方式：`git-igitt --help` 與實際 pane `pane read visible` 包含 `Diff` 與 `[delta]`（或錯誤提示僅在 delta 缺失時出現）

## 2. 選取游標樣式：綠底白字（整列）

- [x] 2.1 修改 `src/ui.rs` 中 5 處 `if color { highlight_style(Style::default().add_modifier(Modifier::UNDERLINED)) }` 為 `Style::default().bg(Color::Green).fg(Color::White)`（必要時評估是否加 `add_modifier(BOLD)`），涵蓋 `draw_open_repo`、`draw_graph`、`draw_branches`、`draw_files`、`draw_models`，並移除 `Modifier` 未使用 import 的警告，驗證方式：`grep -n UNDERLINED src/ui.rs` 回傳 0，且 `grep -n "bg(Color::Green)" src/ui.rs` 回傳 5
- [x] 2.2 檢視 `src/widgets/` 四個自定義 widget 的 `buf.set_style(area, highlight_style)` 無需額外邏輯改動，但確認 `highlight_symbol` 仍為 `"> "` 不影響整列背景（`buf.set_style` 已覆蓋整列 `area`），必要時在 `graph_view.rs` 的 `secondary_highlight_symbol "#"` 分支同樣套用綠底白字，驗證方式：`grep -n highlight_style src/widgets/*.rs` 顯示的 4 處渲染點在彩色模式下皆指向綠底白字定義
- [x] 2.3 在 `color == false` 分支驗證降級：確保 `app.color == false` 時不進入綠底白字分支，`--color never` 下無 ANSI 背景碼，驗證方式：以 `git-igitt --color never` 啟動或在程式碼中單元模擬 `color=false` 時 `highlight_style` 保持 `Style::default()`，且 `grep -n "color.*highlight"` 顯示條件分支完整

## 3. Branch list 預設啟用與可覆蓋機制

- [x] 3.1 將 `src/app.rs:App::new()` 的 `show_branches: false` 改為 `true`，保留 `toggle_branches()` 與 `B` 鍵綁定（`src/main.rs:KeyCode::Char('b') => app.toggle_branches()`）不變，驗證方式：`grep -n "show_branches:" src/app.rs` 顯示 `true`，且啟動後 `draw()` 的 `show_branches || active_view == Branches` 在預設狀態下即配置 `Constraint::Length(25)` 左欄
- [x] 3.2 新增環境變數覆蓋：在 `src/main.rs:env_from_args()` 中讀取 `GIT_IGITT_SHOW_BRANCHES`（`0/false/no/off/false` → `false`，其餘非空 → `true`，缺席 → 由預設 `true` 決定），將解析結果傳入 `App::new` 後覆蓋或直接初始化 `App { show_branches: env_override.unwrap_or(true), .. }`，驗證方式：`GIT_IGITT_SHOW_BRANCHES=0 git-igitt` 啟動後 branch 欄隱藏，`GIT_IGITT_SHOW_BRANCHES=1` 啟動後顯示，且 `grep -n GIT_IGITT_SHOW_BRANCHES src/main.rs` 命中
- [x] 3.3 （可選，依設計 Open Question 決定是否與 3.2 併作）新增 XDG 設定檔覆蓋：在 `XDG_CONFIG_HOME/git-graph/config.toml`（容器內 `/opt/git-graph/config.toml`）支援 `[ui] show_branches = true/false` 或頂層 `show_branches`，讀取失敗或缺鍵時回落至 env/預設，且與 `gleisbau::config::create_config` 的 `models/` 目錄隔離（獨立檔案或同檔不同表，不覆蓋既有 `RepoSettings`），驗證方式：`cat /opt/git-graph/config.toml` 含 `show_branches = false` 時啟動隱藏，缺檔時預設顯示，且 `cargo test` 或手動 `toml::from_str` 解析不影響既有 model 載入
- [x] 3.4 新增設定範本與文件：若採 3.3，則在 `config/git-graph/config.toml` 提供範本並於 `agent/Dockerfile` 加入 `COPY config/git-graph/config.toml /opt/git-graph/config.toml`；若僅採 3.2，則在 `README.md` 或 `patch/` 說明文件中記載 `GIT_IGITT_SHOW_BRANCHES` 用法，驗證方式：`ls config/git-graph/config.toml` 存在或文件含該環境變數說明，且 `docker build` 日誌顯示 `COPY` 成功

## 4. Patch 組織與 Dockerfile 整合

- [x] 4.1 產生合併後 patch：以 `git diff` 或 `diff -u` 對 `v0.2.1` 原始碼（含 delta + 綠底白字 + show_branches）產生單一 `patch/git-igitt-delta.patch`（或拆為 `delta.patch` + `ui.patch` 並更新 Dockerfile 為兩次 `patch -p1`），確保 `patch --dry-run -p1 < patch/...` 回傳 0，驗證方式：`patch -p1 --dry-run -d /tmp/git-igitt < patch/git-igitt-delta.patch` 成功且 `git apply --check` 無衝突
- [x] 4.2 更新 `agent/Dockerfile` 的 `git-tools-builder` 階段：同步 `COPY patch/*.patch` 行與 `patch -p1 -d /tmp/git-igitt < ...` 行，確保 `cargo update -p libgit2-sys --precise "${LIBGIT2_SYS_VERSION}"` 仍在 patch 後執行，驗證方式：`grep -n "git-igitt.*patch" agent/Dockerfile` 顯示新 patch 檔名且順序正確
- [x] 4.3 本地容器建置驗證：執行 `docker buildx bake --var GIT_IGITT_VERSION=0.2.1` 的 `git-tools-builder` 或 `make build-coding-agent`（視資源改為僅建該 stage），確認 `git-igitt --help` 可執行且 `strip` 後二進位存在於 `/git-tools-install/usr/local/bin/git-igitt`，驗證方式：`docker run --rm <image> git-igitt --version` 輸出 `0.2.1` 且 `ldd` 無缺失依賴

## 5. 整合與回歸驗證

- [x] 5.1 Workspace 整合驗證：透過 `./scripts/init-workspace.sh` 重建 Herdr 三 tab 佈局，確認 Tab 2 下方 `git-igitt` pane 啟動即顯示 Branches 欄（左 25 寬），Graph 選取列為綠底白字，`B` 可切換顯隱，`Left/Right` 切 panel、`Tab` 全螢幕、`Ctrl+L/W` 等既有快捷鍵不受影響，驗證方式：`herdr pane read --source visible` 包含 `Branches` 與 `Graph -`，且上下移動選取時 `pane read` 的 ANSI 序號含綠底（`\x1b[42m` 或等價）而非底線（`\x1b[4m`）
- [x] 5.2 Delta 回歸驗證：在全螢幕 Diff 模式下確認 `[delta]` 標題與 `delta` 渲染仍生效，`delta` 未安裝時 `set_error` 路徑提示「is delta installed and on PATH?」且不崩潰，驗證方式：`delta --version` 存在時 `draw_diff` 標題含 `[delta]`，`PATH` 移除 delta 後錯誤訊息正確顯示
- [x] 5.3 非彩色與邊界驗證：以 `git-igitt --color never` 與窄寬度終端（`< 80 cols`）啟動，確認無綠底 ANSI 外洩、無 pane 崩潰，且 `show_branches` 在全螢幕模式下不額外分割欄位，驗證方式：管道輸出 `git-igitt --color never | cat -A` 不含 `\x1b[42m`，且全螢幕下 `Constraint::Length(25)` 不生效

