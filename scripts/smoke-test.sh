#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BAKE_FILE="${BAKE_FILE:-${ROOT_DIR}/docker-bake.hcl}"
IMAGE="${IMAGE:-}"

read_bake_var() {
  local name="$1"
  awk -v name="$name" '
    $1 == "variable" && $2 == "\"" name "\"" { found = 1; next }
    found && $1 == "default" {
      value = $0
      sub(/^[^=]*=[[:space:]]*/, "", value)
      gsub(/^"|"$/, "", value)
      print value
      exit
    }
    found && $1 == "}" { exit }
  ' "$BAKE_FILE"
}

flag_value() {
  local name="$1"
  local value="${!name:-}"
  if [ -n "$value" ]; then
    printf '%s' "$value"
  else
    read_bake_var "$name"
  fi
}

if [ -z "$IMAGE" ]; then
  IMAGE="$(read_bake_var CODING_AGENT_IMAGE)"
fi

INSTALL_GO="$(flag_value INSTALL_GO)"
INSTALL_PYTHON="$(flag_value INSTALL_PYTHON)"
INSTALL_DOCKER_DAEMON="$(flag_value INSTALL_DOCKER_DAEMON)"
INSTALL_NEOVIM="$(flag_value INSTALL_NEOVIM)"
INSTALL_CLAUDE="$(flag_value INSTALL_CLAUDE)"
INSTALL_OPENCODE="$(flag_value INSTALL_OPENCODE)"
INSTALL_CODEX="$(flag_value INSTALL_CODEX)"
INSTALL_HERDR="$(flag_value INSTALL_HERDR)"
INSTALL_RTK="$(flag_value INSTALL_RTK)"
INSTALL_CODEGRAPH="$(flag_value INSTALL_CODEGRAPH)"
INSTALL_CODEGPT="$(flag_value INSTALL_CODEGPT)"
INSTALL_TREESITTER_TOOLCHAIN="$(flag_value INSTALL_TREESITTER_TOOLCHAIN)"
INSTALL_CHROMIUM="$(flag_value INSTALL_CHROMIUM)"
INSTALL_SSHD="$(flag_value INSTALL_SSHD)"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "smoke-test: image not found: ${IMAGE}" >&2
  echo "Build it first with: make build-coding-agent" >&2
  exit 1
fi

docker run --rm -i \
  --entrypoint /bin/bash \
  -e INSTALL_GO="$INSTALL_GO" \
  -e INSTALL_PYTHON="$INSTALL_PYTHON" \
  -e INSTALL_DOCKER_DAEMON="$INSTALL_DOCKER_DAEMON" \
  -e INSTALL_NEOVIM="$INSTALL_NEOVIM" \
  -e INSTALL_CLAUDE="$INSTALL_CLAUDE" \
  -e INSTALL_OPENCODE="$INSTALL_OPENCODE" \
  -e INSTALL_CODEX="$INSTALL_CODEX" \
  -e INSTALL_HERDR="$INSTALL_HERDR" \
  -e INSTALL_RTK="$INSTALL_RTK" \
  -e INSTALL_CODEGRAPH="$INSTALL_CODEGRAPH" \
  -e INSTALL_CODEGPT="$INSTALL_CODEGPT" \
  -e INSTALL_TREESITTER_TOOLCHAIN="$INSTALL_TREESITTER_TOOLCHAIN" \
  -e INSTALL_CHROMIUM="$INSTALL_CHROMIUM" \
  -e INSTALL_SSHD="$INSTALL_SSHD" \
  "$IMAGE" -s <<'SMOKE'
set -euo pipefail

fail() {
  printf 'smoke-test: FAILED: %s\n' "$*" >&2
  exit 1
}

require_command() {
  local command="$1"
  command -v "$command" >/dev/null 2>&1 || fail "missing command: ${command}"
}

require_version() {
  local command="$1"
  shift
  require_command "$command"
  "$command" "$@" >/dev/null 2>&1 || fail "${command} $* failed"
}

require_version git --version
require_version node --version

require_version tmux -V
for command in zsh rg delta lazygit glow bat fzf fd; do
  require_version "$command" --version
done

require_version docker --version
require_version docker buildx version
require_version docker compose version

if [ "$INSTALL_NEOVIM" = "true" ]; then
  require_version nvim --version
  for parser in vimdoc query html hcl dockerfile make; do
    [ -f "/opt/nvim-data/nvim/site/parser/${parser}.so" ] || fail "missing preinstalled treesitter parser: ${parser}"
  done
  if [ "$INSTALL_TREESITTER_TOOLCHAIN" != "true" ]; then
    nvim_tmp="$(mktemp -d)"
    nvim_out="$(HOME="$nvim_tmp" XDG_CONFIG_HOME=/opt XDG_DATA_HOME=/opt/nvim-data XDG_STATE_HOME=/opt/nvim-state \
      nvim --headless -c "edit ${nvim_tmp}/test.hcl" -c "edit ${nvim_tmp}/test.xml" -c 'sleep 1' +qall 2>&1 || true)"
    rm -rf "$nvim_tmp"
    if printf '%s' "$nvim_out" | grep -qE 'Failed to compile parser|tree-sitter build|error:'; then
      fail "nvim emitted treesitter compile error without toolchain: ${nvim_out}"
    fi
  fi
fi

if [ "$INSTALL_CLAUDE" = "true" ]; then
  require_version claude --version
fi

if [ "$INSTALL_OPENCODE" = "true" ]; then
  require_version opencode --version
fi

if [ "$INSTALL_CODEX" = "true" ]; then
  require_version codex --version
fi

if [ "$INSTALL_HERDR" = "true" ]; then
  require_version herdr --version
  if ! XDG_CONFIG_HOME=/opt herdr plugin list 2>/dev/null | grep -Eq 'herdr-openspec|herdr-file-viewer|herdr-last|herdr-pane-id'; then
    fail "herdr plugin list did not report the bundled plugins"
  fi
  [ -f /usr/local/share/zsh/site-functions/_herdr ] || fail "missing herdr zsh completion: /usr/local/share/zsh/site-functions/_herdr"
  grep -q "^#compdef herdr" /usr/local/share/zsh/site-functions/_herdr || fail "herdr zsh completion is not valid"
  zsh -c 'fpath=(/usr/local/share/zsh/site-functions $fpath); autoload -U compinit; compinit -i -d /tmp/smoke-zcompdump; whence -w _herdr | grep -q "function"' || fail "zsh cannot autoload _herdr completion"
fi

if [ "$INSTALL_RTK" = "true" ]; then
  require_version rtk --version
fi

if [ "$INSTALL_CODEGRAPH" = "true" ]; then
  require_version codegraph --version
fi

if [ "$INSTALL_CODEGPT" = "true" ]; then
  [ -f /opt/codegpt/codegpt.yaml ] || fail "missing CodeGPT config: /opt/codegpt/codegpt.yaml"
  require_version codegpt --config /opt/codegpt/codegpt.yaml version
  grep -qF "alias codegpt='codegpt --config /opt/codegpt/codegpt.yaml'" /root/.zshrc \
    || fail "missing codegpt alias in /root/.zshrc"
fi

if [ "$INSTALL_GO" = "true" ]; then
  require_version go version
fi

if [ "$INSTALL_PYTHON" = "true" ]; then
  require_version python3 --version
  require_version openstack --version
fi

if dpkg -s locales-all >/dev/null 2>&1; then
  fail "locales-all must not be installed"
fi

if [ "$INSTALL_DOCKER_DAEMON" != "true" ]; then
  command -v dockerd >/dev/null 2>&1 && fail "dockerd is present without INSTALL_DOCKER_DAEMON=true"
  command -v containerd >/dev/null 2>&1 && fail "containerd is present without INSTALL_DOCKER_DAEMON=true"
fi

require_version make --version

if [ "$INSTALL_TREESITTER_TOOLCHAIN" != "true" ]; then
  command -v gcc >/dev/null 2>&1 && fail "gcc is present without INSTALL_TREESITTER_TOOLCHAIN=true"
fi

if [ "$INSTALL_CHROMIUM" = "true" ]; then
  require_version chromium --version
  dpkg -s fonts-noto-cjk >/dev/null 2>&1 || fail "missing package: fonts-noto-cjk"
else
  command -v chromium >/dev/null 2>&1 && fail "chromium is present without INSTALL_CHROMIUM=true"
  if dpkg -s fonts-noto-cjk >/dev/null 2>&1; then
    fail "fonts-noto-cjk is present without INSTALL_CHROMIUM=true"
  fi
fi

if [ "$INSTALL_SSHD" = "true" ]; then
  require_command sshd
else
  command -v sshd >/dev/null 2>&1 && fail "sshd is present without INSTALL_SSHD=true"
fi

for cache_dir in /root/.npm /root/.cache/pip; do
  if [ -e "$cache_dir" ] && [ -n "$(find "$cache_dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
    fail "package cache is not empty: ${cache_dir}"
  fi
done

for entrypoint in /usr/local/bin/agent-entrypoint /usr/local/bin/herdr-entrypoint /usr/local/bin/herdr-remote-entrypoint /usr/local/bin/nvim-entrypoint; do
  [ -x "$entrypoint" ] || fail "entrypoint is not executable: ${entrypoint}"
done

[ -x /usr/local/bin/git-askpass ] || fail "git-askpass is not executable"
askpass_username="$(GIT_ACCOUNT=smoke-user GIT_TOKEN=smoke-token /usr/local/bin/git-askpass "Username for 'https://example.com': ")"
askpass_password="$(GIT_ACCOUNT=smoke-user GIT_TOKEN=smoke-token /usr/local/bin/git-askpass "Password for 'https://smoke-user@example.com': ")"
[ "$askpass_username" = "smoke-user" ] || fail "git-askpass returned an unexpected username: ${askpass_username}"
[ "$askpass_password" = "smoke-token" ] || fail "git-askpass returned an unexpected password"

echo "smoke-test: OK"
SMOKE
