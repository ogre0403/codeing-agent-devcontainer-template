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
INSTALL_GH="$(flag_value INSTALL_GH)"
INSTALL_GLAB="$(flag_value INSTALL_GLAB)"
INSTALL_TREESITTER_TOOLCHAIN="$(flag_value INSTALL_TREESITTER_TOOLCHAIN)"
INSTALL_CHROMIUM="$(flag_value INSTALL_CHROMIUM)"
HERDR_CORE_VERSION="$(flag_value HERDR_CORE_VERSION)"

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
  -e INSTALL_GH="$INSTALL_GH" \
  -e INSTALL_GLAB="$INSTALL_GLAB" \
  -e INSTALL_TREESITTER_TOOLCHAIN="$INSTALL_TREESITTER_TOOLCHAIN" \
  -e INSTALL_CHROMIUM="$INSTALL_CHROMIUM" \
  -e HERDR_CORE_VERSION="$HERDR_CORE_VERSION" \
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
  expected_hc_version="hc ${HERDR_CORE_VERSION}"
  require_command herdr-core
  require_command hc
  hc_core_ver="$(herdr-core --version)"
  hc_ver="$(hc --version)"
  [ "$hc_core_ver" = "$expected_hc_version" ] || fail "herdr-core --version expected '${expected_hc_version}', got '${hc_core_ver}'"
  [ "$hc_ver" = "$expected_hc_version" ] || fail "hc --version expected '${expected_hc_version}', got '${hc_ver}'"
  [ -L /usr/local/bin/hc ] || fail "/usr/local/bin/hc is not a symlink"
  hc_target="$(readlink /usr/local/bin/hc)"
  [ "$hc_target" = "herdr-core" ] || fail "/usr/local/bin/hc symlink target expected 'herdr-core', got '${hc_target}'"
  if command -v herdr >/dev/null 2>&1; then
    fail "legacy herdr binary must not be present"
  fi
  [ ! -e /opt/herdr ] && [ ! -L /opt/herdr ] || fail "legacy /opt/herdr must not be present"
  [ -f /opt/herdr-core/config.toml ] || fail "missing herdr-core config: /opt/herdr-core/config.toml"
  [ -f /opt/herdr-file-viewer/config.toml ] || fail "missing herdr-file-viewer config: /opt/herdr-file-viewer/config.toml"

  require_command herdr-file-viewer
  fv_default_dir="$(XDG_CONFIG_HOME=/opt herdr-file-viewer --open-direction)"
  [ "$fv_default_dir" = "right" ] || fail "herdr-file-viewer default --open-direction expected 'right', got '${fv_default_dir}'"
  fv_tmp_xdg="$(mktemp -d)"
  mkdir -p "${fv_tmp_xdg}/herdr-file-viewer"
  printf 'open_direction = "down"\n' > "${fv_tmp_xdg}/herdr-file-viewer/config.toml"
  fv_override_dir="$(XDG_CONFIG_HOME="$fv_tmp_xdg" herdr-file-viewer --open-direction)"
  rm -rf "$fv_tmp_xdg"
  [ "$fv_override_dir" = "down" ] || fail "herdr-file-viewer override --open-direction expected 'down', got '${fv_override_dir}'"

  require_command herdr-openspec
  set +e
  openspec_ui_out="$(herdr-openspec ui </dev/null 2>&1)"
  openspec_ui_rc=$?
  set -e
  [ "$openspec_ui_rc" -eq 3 ] || fail "herdr-openspec ui </dev/null expected exit code 3, got ${openspec_ui_rc}: ${openspec_ui_out}"
  printf '%s' "$openspec_ui_out" | grep -qi 'not a terminal' || fail "herdr-openspec ui </dev/null missing 'not a terminal': ${openspec_ui_out}"
else
  for p in \
    /usr/local/bin/herdr-core \
    /usr/local/bin/hc \
    /usr/local/bin/herdr-file-viewer \
    /usr/local/bin/herdr-openspec \
    /opt/herdr-core \
    /opt/herdr-file-viewer; do
    if [ -e "$p" ] || [ -L "$p" ]; then
      fail "herdr artifact present without INSTALL_HERDR=true: ${p}"
    fi
  done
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

if [ "$INSTALL_GH" = "true" ]; then
  require_version gh --version
  [ -x /opt/gh/bin/gh ] || fail "missing gh binary: /opt/gh/bin/gh"
  [ -L /usr/local/bin/gh ] || fail "/usr/local/bin/gh is not a symlink"
  [ "$(readlink /usr/local/bin/gh)" = "/opt/gh/bin/gh" ] || fail "gh symlink target mismatch"
  [ -d /opt/gh ] || fail "missing gh config dir: /opt/gh"
  [ "${GH_CONFIG_DIR:-}" = "/opt/gh" ] || fail "GH_CONFIG_DIR expected '/opt/gh', got '${GH_CONFIG_DIR:-}'"
else
  if [ -e /opt/gh ] || [ -L /opt/gh ] || [ -e /usr/local/bin/gh ] || [ -L /usr/local/bin/gh ]; then
    fail "gh artifact present without INSTALL_GH=true"
  fi
fi

if [ "$INSTALL_GLAB" = "true" ]; then
  require_version glab --version
  [ -x /opt/glab/bin/glab ] || fail "missing glab binary: /opt/glab/bin/glab"
  [ -L /usr/local/bin/glab ] || fail "/usr/local/bin/glab is not a symlink"
  [ "$(readlink /usr/local/bin/glab)" = "/opt/glab/bin/glab" ] || fail "glab symlink target mismatch"
  [ -d /opt/glab ] || fail "missing glab install dir: /opt/glab"
  [ -d /opt/glab-cli ] || fail "missing glab config dir: /opt/glab-cli"
  [ "${XDG_CONFIG_HOME:-}" = "/opt" ] || fail "XDG_CONFIG_HOME expected '/opt'"
else
  if [ -e /opt/glab ] || [ -L /opt/glab ] || [ -e /opt/glab-cli ] || [ -L /opt/glab-cli ] || [ -e /usr/local/bin/glab ] || [ -L /usr/local/bin/glab ]; then
    fail "glab artifact present without INSTALL_GLAB=true"
  fi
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

command -v sshd >/dev/null 2>&1 && fail "sshd must not be installed"
openssh_server_status="$(dpkg-query -W -f='${Status}\n' openssh-server 2>/dev/null || true)"
if [ "$openssh_server_status" = "install ok installed" ]; then
  fail "openssh-server must not be installed"
fi
require_command ssh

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
# git-askpass: github.com → GH_TOKEN, others → GITLAB_TOKEN, fallback GIT_TOKEN
gh_askpass_pwd="$(GH_TOKEN=gh-token GITLAB_TOKEN=glab-token GIT_TOKEN=fallback /usr/local/bin/git-askpass "Password for 'https://github.com/owner/repo': ")"
[ "$gh_askpass_pwd" = "gh-token" ] || fail "git-askpass github pwd expected 'gh-token', got '${gh_askpass_pwd}'"
glab_askpass_pwd="$(GH_TOKEN=gh-token GITLAB_TOKEN=glab-token /usr/local/bin/git-askpass "Password for 'https://gitlab.example.com/group/proj': ")"
[ "$glab_askpass_pwd" = "glab-token" ] || fail "git-askpass gitlab pwd expected 'glab-token', got '${glab_askpass_pwd}'"
fallback_gh_pwd="$(GIT_TOKEN=fallback /usr/local/bin/git-askpass "Password for 'https://github.com/owner/repo': ")"
[ "$fallback_gh_pwd" = "fallback" ] || fail "git-askpass fallback github expected 'fallback', got '${fallback_gh_pwd}'"

echo "smoke-test: OK"
SMOKE
