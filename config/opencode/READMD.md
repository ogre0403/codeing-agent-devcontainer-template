# OpenCode configuration

## Configuration Paths

| 用途 | 實際生效路徑（XDG_CONFIG_HOME=/opt） | 標準路徑（無 XDG） | 說明 |
|------|-------------------------------------|-------------------|------|
| Server / Project 設定 | `/opt/opencode/opencode.json` | `~/.config/opencode/opencode.json` | 遵循 `https://opencode.ai/config.json` schema，管 plugins、mcp、providers |
| CLI / TUI 設定 | `/opt/opencode/cli.json` | `~/.config/opencode/cli.json` | 遵循 `https://opencode.ai/v2/cli.json` schema，管外觀、sidebar、tabs 等 |

> **注意 1**：`sidebar` 是 CLI 層設定，**不能**放在 `opencode.json`。必須放在 `cli.json` 的 `session.sidebar`（可選值 `auto` \| `hide`）。
> 本專案已將 `config/opencode/cli.json` 預設為 `hide`。

> **注意 2**：本 codebase 的 `agent/Dockerfile` 設定了 `ENV XDG_CONFIG_HOME=/opt` 並加上 `alias opencode='XDG_CONFIG_HOME=/opt opencode'`（見 `agent/Dockerfile:793-817`），因此 **opencode UI 實際讀取的是 `/opt/opencode/cli.json`，不是 `~/.config/opencode/cli.json`**。`.devcontainer/devcontainer.json` 目前的 volume `opencode_config → /root/.config/opencode/` 與此不一致，屬於遺留不匹配；已在 `.devcontainer/postCreateCommand.sh` 同步兩個路徑，並在 `agent/Dockerfile` 加入 `COPY config/opencode/cli.json /opt/opencode/cli.json` 以確保新 image 即預設 `hide`。若要持久化，建議將 devcontainer mount 改為 `source=opencode_config,target=/opt/opencode,type=volume` 或兩邊同步。

### 預設隱藏 Sidebar 設定

`config/opencode/cli.json`:

```json
{
  "$schema": "https://opencode.ai/v2/cli.json",
  "session": {
    "sidebar": "hide"
  }
}
```

手動套用（需同時顧及 XDG）：

```shell
# 標準路徑
cp config/opencode/cli.json ~/.config/opencode/cli.json
# XDG 路徑（本專案實際生效位置）
cp config/opencode/cli.json /opt/opencode/cli.json
# 或臨時覆蓋
OPENCODE_CLI_CONFIG_CONTENT='{"session":{"sidebar":"hide"}}' opencode
# 驗證
cat /opt/opencode/cli.json | grep sidebar
cat ~/.config/opencode/cli.json | grep sidebar
```

## 原始 Opencode.json 路徑

```shell
~/.config/opencode/opencode.json
```

```shell
# launch chromium in container
chromium --no-sandbox --remote-debugging-port=9222

# launch Chrome in host MacOS
open -n -a "Google Chrome"  --args --remote-debugging-port=9222   --user-data-dir="/tmp/test"
```
