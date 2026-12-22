#!/bin/sh
# 建立 image 級 container 注意事項到各 AI 工具實際讀取位置的 soft link
# 來源必須是非 volume 路徑，否則換 volume 就被蓋掉
# 來源: config/instructions/container.md -> image 內 /opt/coding-agent/instructions.md
# 參考: .devcontainer/devcontainer.json:77-83 (5 個 HOME volumes), agent/lib/common.sh:common_init
set -eu

SRC="${1:-/opt/coding-agent/instructions.md}"
FORCE=0
if [ "${2:-}" = "--force" ] || [ "${2:-}" = "-f" ]; then
  FORCE=1
fi
if [ "${3:-}" = "--force" ] || [ "${3:-}" = "-f" ]; then
  FORCE=1
fi

if [ ! -f "$SRC" ]; then
  # Fallback: devcontainer 或未重建 image 時，從 workspace 取得
  for _cand in "/workspaces/codeing-agent-devcontainer/config/instructions/container.md" "$HOME/.config/opencode/../../../workspaces/codeing-agent-devcontainer/config/instructions/container.md" "./config/instructions/container.md"; do
    if [ -f "$_cand" ]; then
      mkdir -p "$(dirname "$SRC")" 2>/dev/null || true
      cp "$_cand" "$SRC" 2>/dev/null || true
      echo "link-container-instructions: bootstrapped $SRC from $_cand" >&2
      break
    fi
  done
fi
if [ ! -f "$SRC" ]; then
  echo "link-container-instructions: source not found: $SRC" >&2
  echo "  build image: make build-coding-agent (COPY config/instructions/container.md -> $SRC)" >&2
  exit 1
fi

_home="${HOME:-/root}"

# 保證父目錄存在（這些目錄背後是 volume，第一次可能還沒建）
mkdir -p "$_home/.config/opencode" "$_home/.codex" "$_home/.claude_setting/claude" 2>/dev/null || true
mkdir -p /opt/opencode 2>/dev/null || true

# 確保 /root/.claude -> /root/.claude_setting/claude 與 common.sh 一致
if [ ! -L "$_home/.claude" ] || [ "$(readlink "$_home/.claude" 2>/dev/null)" != "$_home/.claude_setting/claude" ]; then
  ln -sfn "$_home/.claude_setting/claude" "$_home/.claude" 2>/dev/null || true
fi
# .agents/skills -> .claude/skills 的共享也補上，避免 opencode 只吃 skills 目錄
if [ -d "$_home/.agents/skills" ] && [ ! -e "$_home/.claude/skills" ]; then
  ln -sfn "$_home/.agents/skills" "$_home/.claude/skills" 2>/dev/null || true
fi

link_if_needed() {
  _dst="$1"
  if [ -L "$_dst" ] && [ "$(readlink "$_dst" 2>/dev/null)" = "$SRC" ]; then
    return 0
  fi
  if [ -e "$_dst" ] && [ ! -L "$_dst" ] && [ "$FORCE" -eq 0 ]; then
    echo "skip (exists, use --force to overwrite): $_dst -> $SRC" >&2
    return 0
  fi
  ln -sfn "$SRC" "$_dst"
  echo "linked: $_dst -> $SRC"
}

append_if_needed() {
  _dst="$1"
  if [ -L "$_dst" ] && [ "$(readlink "$_dst" 2>/dev/null)" = "$SRC" ]; then
    return 0
  fi
  if [ -f "$_dst" ] && grep -q "coding-agent/instructions" "$_dst" 2>/dev/null; then
    return 0
  fi
  if [ -f "$_dst" ] && [ "$FORCE" -eq 0 ]; then
    printf '\n@%s\n' "$SRC" >> "$_dst" 2>/dev/null || true
    echo "appended include: $_dst -> $SRC"
    return 0
  fi
  if [ -e "$_dst" ] && [ ! -L "$_dst" ] && [ "$FORCE" -eq 0 ]; then
    echo "skip (exists, use --force to overwrite): $_dst -> $SRC" >&2
    return 0
  fi
  ln -sfn "$SRC" "$_dst"
  echo "linked: $_dst -> $SRC"
}

# opencode 實際 watch 的全域位置（log: watcher subscribe /root/.config/opencode/AGENTS.md）- 原本為空可直接 link
link_if_needed "$_home/.config/opencode/AGENTS.md"
# opencode 保底位置（非 volume，多主機用 image 就有）
link_if_needed "/opt/opencode/AGENTS.md"
# codex / claude 已有 RTK + CodeGraph 內容，改用 @ 追加避免覆蓋
append_if_needed "$_home/.codex/AGENTS.md"
append_if_needed "$_home/.claude_setting/claude/CLAUDE.md"
# 根目錄保底（log 也有 /root/AGENTS.md /root/CLAUDE.md）
link_if_needed "$_home/AGENTS.md"
link_if_needed "$_home/CLAUDE.md"

echo "done. verify: ls -l $_home/.config/opencode/AGENTS.md $_home/.codex/AGENTS.md $_home/.claude/CLAUDE.md /opt/opencode/AGENTS.md"
