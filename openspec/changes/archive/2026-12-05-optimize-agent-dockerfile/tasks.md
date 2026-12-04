# Tasks

## 1. P0：立即尺寸優化

- [x] 1.1 將 runtime 與 builder base 改為 `node:26-trixie-slim`（或 digest-pinned 等價版本），並在 runtime apt 清單明確補齊 slim 缺少的必要套件；以 `docker build` 成功、`git --version`、`node --version` 與必要工具 `command -v` 全部通過，且 `dpkg -s locales-all` 失敗作為驗證。
- [x] 1.2 將 `zsh-in-docker` 改為先下載再以 `-x` 執行，避免安裝 `locales-all`；以 image 內 `dpkg -s locales-all` 失敗、`zsh -lic 'echo ok'` 成功，且 `.zshrc` 仍含指定 theme/plugin 作為驗證。
- [x] 1.3 為 apt、npm、pip、cargo 加上 BuildKit cache mount，並在 Dockerfile 啟用 `# syntax=docker/dockerfile:1`；以建置後 `/root/.npm`、`/root/.cache/pip` 為空或不存在，且第二次建置可重用 cache 作為驗證。
- [x] 1.4 Docker 改為只安裝 `docker-ce-cli`、`docker-buildx-plugin`、`docker-compose-plugin`，新增 `INSTALL_DOCKER_DAEMON=false` opt-in；以預設 image 內 `dockerd`、`containerd` 不存在且 `docker version` 可執行，`INSTALL_DOCKER_DAEMON=true` 時才包含 daemon 作為驗證。
- [x] 1.5 新增 `scripts/check-image-size.sh`，讀取 image 大小並與設定的 3.0 GiB 預算比較；以目前 baseline 執行會非零結束、調高預算後會零結束作為驗證。
- [x] 1.6 更新 `Makefile` 與 `README.md` 的建置說明，涵蓋 slim base、BuildKit cache 與 Docker CLI-only 行為；以文件中的建置命令實際執行成功並產生可啟動 image 作為驗證。

## 2. P1：可維護性與建置穩定性

- [x] 2.1 從 runtime apt 清單移除 `libicu-dev`；以 `dpkg -s libicu-dev` 失敗，且 `node`、`git`、`nvim`、`opencode` 版本查詢仍成功作為驗證。
- [x] 2.2 修改 `git-builder`：使用 `make -j"$(nproc)"`、`NO_GETTEXT=YesPlease`、`NO_TCLTK=YesPlease`，在 `/git-install` 內 strip ELF，並移除未使用的 `cargo`；以 `git --version` 成功、`readelf -S` 無 debug section、Git 安裝層尺寸下降作為驗證。
- [x] 2.3 在 `herdr-plugins-builder` 安裝 Herdr 本體與全部 plugin（含 `herdr-last`、`herdr-pane-id`），strip 並 prune 非必要檔案，runtime 只 `COPY`；以 `herdr --version`、`XDG_CONFIG_HOME=/opt herdr plugin list` 顯示全部 plugin，且 runtime 不再執行 installer/plugin install 作為驗證。
- [x] 2.4 新增 `.dockerignore` allowlist，只保留 `agent/`、`config/`、`patch/` 等必要路徑；以 build context 不含 `.git`、`.codegraph`、cache 與 secrets，且 Dockerfile 所需檔案仍存在作為驗證。
- [x] 2.5 新增 `docker-bake.hcl` 作為版本單一來源，`Makefile` 改為呼叫 `docker buildx bake`，移除 Dockerfile 會誤用的版本預設並修正 `GO_VERSION` 不一致；以 `make` 與 bake 使用相同 Go 版本、直接 `docker build` 缺少必要 arg 時 fail-fast 作為驗證。
- [x] 2.6 移除 `GIT_USER_NAME`/`GIT_USER_EMAIL` build args，改由共用 entrypoint 從 runtime 環境變數設定；以 `docker history` 不含身分、以環境變數啟動後 `git config --global user.name` 正確作為驗證。
- [x] 2.7 固定所有外部輸入：base digest、installer 版本、`@latest` 與 `main`/`master` 改成 tag/commit；以掃描不到 `@latest`/浮動分支、建置成功，且 README 記錄升級流程作為驗證。
- [x] 2.8 以 `COPY --chmod=0755` 取代最後的 `chmod +x` RUN；以 entrypoint 檔案權限為 0755、`docker history` 不再有 chmod layer 作為驗證。
- [x] 2.9 在 CI 加入 `docker build --check` 或 hadolint、image size check 與 smoke test；以刻意注入 lint/size 問題時 CI 失敗、正常變更時 CI 通過作為驗證。
- [x] 2.10 更新 `README.md`，說明版本來源、build args、Git 身分環境變數與建置入口；以文件中的命令逐項可執行作為驗證。

## 3. P2：重構與可選功能

- [x] 3.1 將 npm 全域套件安裝拆到獨立 builder stage，只複製安裝樹到 runtime，並清除 cache；以 `/root/.npm` 不存在、所有 CLI `--version` 成功、對應 layer 明顯縮小作為驗證。
- [x] 3.2 為 Go、Python、Docker daemon 與各 agent 建立文件化的 build arg/target，預設維持目前功能；以預設建置功能清單不變、關閉任一選項後對應 binary/套件消失且其他工具仍可用，並同步更新 README 作為驗證。
- [x] 3.3 prune herdr、codex、nvim 與 plugin checkout 的 `.git`、tests、assets、未使用 voice 資源；以 runtime 掃不到 `.git`、各工具版本查詢成功、image 尺寸下降作為驗證。
- [x] 3.4 新增 `agent/lib/common.sh` 共用初始化，三個 entrypoint 只保留專屬邏輯；以三個 entrypoint 都能啟動、PATH/alias 行為不變作為驗證。
- [x] 3.5 移除 Dockerfile 與 entrypoint 重複的 Git pager/alias 設定，只保留單一定義位置；以行為不變且搜尋不到重複設定作為驗證。
- [x] 3.6 在 build time 預先安裝常用 treesitter parser，預設移除 `gcc`/`make`，提供 `INSTALL_TREESITTER_TOOLCHAIN=false` opt-in；以預設 image 無 `gcc`、支援語言 parser 可用、opt-in 建置含編譯器，並更新 README 作為驗證。
- [x] 3.7 執行整合驗證：預設完整建置、image 尺寸 ≤ 3.0 GiB、所有已啟用工具 smoke test 通過、`docker history` 無異常大 layer；以 CI 與本機結果一致作為驗證。

## Workflow follow-up

- 專案審查通過後 archive 此 change。
- Archive 後確認主 specs 與實作結果一致。
