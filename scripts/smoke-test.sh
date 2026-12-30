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
CODEX_RELEASE="$(flag_value CODEX_RELEASE)"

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
  -e CODEX_RELEASE="$CODEX_RELEASE" \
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

# --- Codex pinning, RTK templates and startup hardening ----------------------
COMMON=/usr/local/lib/coding-agent/common.sh
WORK="$(mktemp -d /tmp/smoke-runtime.XXXXXX)"
chmod 0755 "$WORK"

# call [-u user] [-p python-patch] function args...: run one common.sh function,
# optionally patching the embedded Python prelude to inject faults.
call() {
  local user="" patch=""
  while :; do
    case "$1" in
      -u) user="$2"; shift 2 ;;
      -p) patch="$2"; shift 2 ;;
      *) break ;;
    esac
  done
  local script='
    . "$COMMON"
    if [ -n "$PATCH" ]; then
      _ca_python() { { _ca_py_prelude; printf "%s\n" "$PATCH"; cat; } | python3 -I - "$@"; }
    fi
    "$@"'
  if [ -n "$user" ]; then
    COMMON="$COMMON" PATCH="$patch" gosu "$user" sh -c "$script" sh "$@" </dev/null 2>&1
  else
    COMMON="$COMMON" PATCH="$patch" sh -c "$script" sh "$@" </dev/null 2>&1
  fi
}
quiet() { local out; out="$(call "${@:2}")" || fail "$1: non-zero exit: $out"; [ -z "$out" ] || fail "$1: unexpected output: $out"; }
warns() { local out; out="$(call "${@:2}")" || fail "$1: non-zero exit: $out"; case "$out" in *Traceback*) fail "$1: $out" ;; *warning:*) ;; *) fail "$1: expected a warning, got: $out" ;; esac; }
eq() { [ "$2" = "$3" ] || fail "$1: expected '$3', got '$2'"; }
meta() { stat -c '%u:%g:%a:%h:%s:%Y:%Z' "$1"; }
tree_sum() { (cd "$1" && find . -printf '%p %U:%G %m %l\n' | sort && find . -type f -size -2M -exec sha256sum {} + | sort) | sha256sum; }
NO_PROC_FD='PROC_FD = "/nonexistent"'
NO_FDINFO='FDINFO = "/nonexistent"'

eq "/opt mode" "$(stat -c %U:%G:%a /opt)" root:root:1777
protected_before="$(for d in /opt/codex /etc/codex /opt/rtk /opt/coding-agent; do [ ! -d "$d" ] || tree_sum "$d"; done)"

if [ "$INSTALL_CODEX" = "true" ]; then
  eq "codex version" "$(codex --version </dev/null)" "codex-cli ${CODEX_RELEASE}"
  eq "/etc/codex" "$(stat -c %U:%G:%a /etc/codex)" root:root:755
  eq "requirements.toml" "$(stat -c %U:%G:%a /etc/codex/requirements.toml)" root:root:644
  codex features list </dev/null 2>/dev/null | grep -E '^daemon_updates[[:space:]].*false$' >/dev/null || fail "daemon_updates is not false"
  eq "/opt/codex" "$(stat -c %U:%G:%a /opt/codex)" root:root:755
  [ -z "$(find /opt/codex \( ! -user root -o ! -group root -o ! -type l -perm /022 \) -print -quit)" ] || fail "/opt/codex is not root-owned and read-only"
  for cmd in 'touch /opt/codex/x' 'mv /opt/codex /opt/codex2' 'rm -f /etc/codex/requirements.toml' 'echo x >> /etc/codex/requirements.toml' 'mv /etc/codex /etc/codex2'; do
    ! gosu node sh -c "$cmd" 2>/dev/null || fail "non-root could run: $cmd"
  done
  quiet "protected path guard" verify_codex_protected_paths

  IMG_PKG=/opt/codex/packages/standalone/current
  new_home() { local h; h="$(mktemp -d "$WORK/home.XXXXXX")"; chmod 0755 "$h"; printf '%s' "$h"; }
  daemon_dir() { mkdir -p -m 0755 "$1/.codex" "$1/.codex/packages" "$1/.codex/packages/app-server-daemon"; printf '%s' "$1/.codex/packages/app-server-daemon"; }
  link_of() { readlink "$1/.codex/packages/app-server-daemon/current" || true; }

  h="$(new_home)"; quiet "align: fresh" align_codex_daemon_package "$h"; eq "align: fresh" "$(link_of "$h")" "$IMG_PKG"
  eq "align: lock mode" "$(stat -c %a "$h/.codex/packages/app-server-daemon/install.lock")" 600
  [ ! -e "$h/.codex/packages/app-server-daemon/releases" ] || fail "align created releases/"

  h="$(new_home)"; d="$(daemon_dir "$h")"; mkdir -p "$d/releases/0.180.0-x/bin"; echo keep > "$d/releases/0.180.0-x/bin/codex"
  echo a > "$d/auto-update-version"; echo b > "$d/selection-history"; echo c > "$h/.codex/config.toml"; echo e > "$h/.codex/AGENTS.md"
  ln -s releases/0.180.0-x "$d/current"
  quiet "align: relink" align_codex_daemon_package "$h"; eq "align: relink" "$(link_of "$h")" "$IMG_PKG"
  eq "align: user data" "$(cat "$d/releases/0.180.0-x/bin/codex" "$d/auto-update-version" "$d/selection-history" "$h/.codex/config.toml" "$h/.codex/AGENTS.md" | tr -d '\n')" keepabce
  [ -z "$(find "$d" -name '.current.align.*')" ] || fail "align left a temporary symlink"

  # Untrusted paths: nothing outside or inside may change.
  h="$(new_home)"; mkdir "$h/real"; ln -s real "$h/link"
  warns "align: symlinked ancestor" align_codex_daemon_package "$h/link"
  mkdir -m 0775 "$h/shared"; chgrp node "$h/shared"; warns "align: group-writable ancestor" align_codex_daemon_package "$h/shared"
  mkdir -m 0777 "$h/world"; warns "align: world-writable ancestor" align_codex_daemon_package "$h/world"
  mkdir -m 1777 "$h/sticky"; chown node "$h/sticky"; warns "align: non-root sticky ancestor" align_codex_daemon_package "$h/sticky"
  for sub in real shared world sticky; do [ ! -e "$h/$sub/.codex" ] || fail "align wrote below untrusted $sub"; done
  for bad in relative/path "$h/real/../real"; do CODEX_HOME="$bad" warns "align: CODEX_HOME=$bad" align_codex_daemon_package "$h"; done
  for sub in "" /packages /packages/app-server-daemon; do
    h="$(new_home)"; d="$(daemon_dir "$h")"; mv "$h/.codex$sub" "$h/moved"; ln -s "$h/moved" "$h/.codex$sub"
    warns "align: symlinked .codex$sub" align_codex_daemon_package "$h"
    [ -z "$(find "$h/moved" -name current -o -name install.lock)" ] || fail "align followed .codex$sub"
    h="$(new_home)"; d="$(daemon_dir "$h")"; chown node "$h/.codex$sub"
    warns "align: foreign .codex$sub" align_codex_daemon_package "$h"; eq "align: foreign" "$(link_of "$h")" ""
  done
  h="$(new_home)"; d="$(daemon_dir "$h")"; echo file > "$d/current"
  warns "align: regular current" align_codex_daemon_package "$h"; eq "align: regular current" "$(cat "$d/current")" file
  h="$(new_home)"; d="$(daemon_dir "$h")"; mkdir "$d/current"
  warns "align: directory current" align_codex_daemon_package "$h"; [ -d "$d/current" ] || fail "align replaced a directory"

  # install.lock hardening.
  for kind in symlink fifo hardlink foreign; do
    h="$(new_home)"; d="$(daemon_dir "$h")"; ln -s old "$d/current"; echo s > "$h/sentinel"; chmod 0644 "$h/sentinel"
    case "$kind" in
      symlink) ln -s "$h/sentinel" "$d/install.lock" ;;
      fifo) mkfifo "$d/install.lock" ;;
      hardlink) ln "$h/sentinel" "$d/install.lock" ;;
      foreign) touch "$d/install.lock"; chown node "$d/install.lock" ;;
    esac
    before="$(meta "$h/sentinel")"
    warns "align: $kind lock" align_codex_daemon_package "$h"
    eq "align: $kind lock" "$(link_of "$h")" old; eq "align: $kind sentinel" "$(meta "$h/sentinel")" "$before"
  done
  for mode in 0644 0700 0666; do
    h="$(new_home)"; d="$(daemon_dir "$h")"; touch "$d/install.lock"; chmod "$mode" "$d/install.lock"
    quiet "align: $mode lock" align_codex_daemon_package "$h"; eq "align: $mode lock" "$(stat -c %a "$d/install.lock")" 600
  done

  # /proc/self/fd unavailable: aligned, no lock yet, existing lock.
  quiet "align: no procfd, aligned" -p "$NO_PROC_FD" align_codex_daemon_package "$h"
  h="$(new_home)"; quiet "align: no procfd, new lock" -p "$NO_PROC_FD" align_codex_daemon_package "$h"; eq "align: no procfd" "$(link_of "$h")" "$IMG_PKG"
  h="$(new_home)"; d="$(daemon_dir "$h")"; touch "$d/install.lock"; ln -s old "$d/current"
  warns "align: no procfd, old lock" -p "$NO_PROC_FD" align_codex_daemon_package "$h"; eq "align: no procfd" "$(link_of "$h")" old

  # Same-owner directory without write permission.
  h="$(new_home)"; d="$(daemon_dir "$h")"; ln -s "$IMG_PKG" "$d/current"; chown -hR node:node "$h"; chmod 0555 "$d"
  quiet "align: read-only aligned" -u node align_codex_daemon_package "$h"
  [ ! -e "$d/install.lock" ] || fail "fast path created a lock"
  h="$(new_home)"; d="$(daemon_dir "$h")"; ln -s old "$d/current"; chown -hR node:node "$h"; chmod 0555 "$d"
  warns "align: read-only unaligned" -u node align_codex_daemon_package "$h"; eq "align: read-only" "$(link_of "$h")" old

  # Lock cooperation: timeout, short hold, parallel starts, and Codex itself.
  hold_lock() {
    python3 -c 'import fcntl,os,sys,time
f=os.open(sys.argv[1],os.O_CREAT|os.O_RDWR,0o600); fcntl.flock(f,fcntl.LOCK_EX); open(sys.argv[3],"w").close(); time.sleep(float(sys.argv[2]))' "$1" "$2" "$1.held" </dev/null &
    HOLDER=$!
    while [ ! -e "$1.held" ]; do sleep 0.02; done; rm -f "$1.held"
  }
  h="$(new_home)"; d="$(daemon_dir "$h")"; hold_lock "$d/install.lock" 4
  warns "align: lock timeout" align_codex_daemon_package "$h"; eq "align: lock timeout" "$(link_of "$h")" ""; wait "$HOLDER"
  hold_lock "$d/install.lock" 0.7; quiet "align: short lock" align_codex_daemon_package "$h"; eq "align: short lock" "$(link_of "$h")" "$IMG_PKG"; wait "$HOLDER"
  h="$(new_home)"; pids=()
  for _ in 1 2 3 4 5 6 7 8; do call align_codex_daemon_package "$h" >> "$h/parallel.log" & pids+=($!); done
  wait "${pids[@]}"; [ ! -s "$h/parallel.log" ] || fail "align: parallel: $(cat "$h/parallel.log")"
  eq "align: parallel" "$(link_of "$h")" "$IMG_PKG"

  DAEMON_HOMES=()
  stop_daemons() { local c; for c in ${DAEMON_HOMES[@]+"${DAEMON_HOMES[@]}"}; do CODEX_HOME="$c" timeout 20 codex app-server daemon stop </dev/null >/dev/null 2>&1 || true; done; }
  trap 'stop_daemons; rm -rf "$WORK"' EXIT
  check_daemon() { # label CODEX_HOME exe-prefix
    local v pid
    v="$(CODEX_HOME="$2" codex app-server daemon version </dev/null 2>/dev/null)" || fail "$1: daemon version failed"
    printf '%s' "$v" | python3 -c 'import json,sys
d=json.load(sys.stdin); want=sys.argv[1]
got=[d.get(k) for k in ("cliVersion","managedCodexVersion","appServerVersion")]
sys.exit(0 if got==[want]*3 else f"daemon versions {got} != {want}")' "$CODEX_RELEASE" || fail "$1: version mismatch: $v"
    pid="$(for p in /proc/[0-9]*; do
      { tr '\0' '\n' < "$p/environ"; } 2>/dev/null | grep -xF "CODEX_HOME=$2" >/dev/null || continue
      { tr '\0' ' ' < "$p/cmdline"; } 2>/dev/null | grep 'app-server' >/dev/null && echo "${p#/proc/}"
    done | head -n1)"
    [ -n "$pid" ] || fail "$1: daemon process not found"
    case "$(readlink "/proc/$pid/exe")" in "$3"*) ;; *) fail "$1: daemon runs $(readlink "/proc/$pid/exe")" ;; esac
    ! pgrep -f pid-update-loop >/dev/null || fail "$1: pid-update-loop is running"
    ! CODEX_HOME="$2" codex app-server daemon update </dev/null >/dev/null 2>&1 || fail "$1: daemon update was not rejected"
  }

  # Codex's own install path waits for the same lock (bypassing the entrypoint).
  c="$WORK/bypass"; mkdir -p "$c/packages/app-server-daemon"; hold_lock "$c/packages/app-server-daemon/install.lock" 2.5
  DAEMON_HOMES+=("$c"); t0="$(date +%s%N)"
  CODEX_HOME="$c" timeout 60 codex app-server daemon start </dev/null >/dev/null 2>&1 || fail "bypass: daemon start failed"
  [ $(( ($(date +%s%N) - t0) / 1000000 )) -ge 2000 ] || fail "codex did not wait for install.lock"
  wait "$HOLDER"
  check_daemon bypass "$c" "$c/packages/app-server-daemon/releases/${CODEX_RELEASE}-"
  stop_daemons

  # End to end through the real entrypoint, twice, without warnings.
  e2e=/root/smoke-codex-home
  for round in 1 2; do
    out="$(HOME="$e2e" CODEX_HOME="$e2e/.codex" /usr/local/bin/herdr-entrypoint true </dev/null 2>&1)" || fail "entrypoint round $round failed: $out"
    [ -z "$out" ] || fail "entrypoint round $round printed: $out"
  done
  DAEMON_HOMES+=("$e2e/.codex"); trap 'stop_daemons; rm -rf "$WORK" /root/smoke-codex-home' EXIT
  CODEX_HOME="$e2e/.codex" timeout 60 codex app-server daemon start </dev/null >/dev/null 2>&1 || fail "daemon start failed"
  check_daemon entrypoint "$e2e/.codex" "/opt/codex/packages/standalone/releases/${CODEX_RELEASE}-"
  [ ! -e "$e2e/.codex/packages/app-server-daemon/releases" ] || fail "daemon copied releases/"
  stop_daemons
else
  for p in /etc/codex /opt/codex /usr/local/bin/codex; do
    if [ -e "$p" ] || [ -L "$p" ]; then fail "codex artifact present without INSTALL_CODEX=true: ${p}"; fi
  done
  trap 'rm -rf "$WORK"' EXIT
fi

# --- HOME links and Git identity ---------------------------------------------
h="$WORK/links"; mkdir "$h"
quiet "links: fresh" init_home_agent_links_safe "$h"; quiet "links: repeated" init_home_agent_links_safe "$h"
eq "links: .claude" "$(readlink "$h/.claude")" "$h/.claude_setting/claude"
eq "links: skills" "$(readlink "$h/.claude/skills")" "$h/.agents/skills"
for f in .codex/AGENTS.md .claude_setting/claude/CLAUDE.md; do
  [ ! -L "$h/$f" ] || fail "links: $f is a symlink"; eq "links: $f" "$(cat "$h/$f")" "@/opt/coding-agent/instructions.md"
  echo mine > "$h/$f"; chmod 0640 "$h/$f"; chown node:node "$h/$f"
  quiet "links: append" init_home_agent_links_safe "$h"
  eq "links: append" "$(tr '\n' '|' < "$h/$f")" 'mine||@/opt/coding-agent/instructions.md|'
  eq "links: metadata" "$(stat -c %U:%G:%a:%h "$h/$f")" node:node:640:1
  ln -sf /opt/coding-agent/instructions.md "$h/$f"; quiet "links: legacy" init_home_agent_links_safe "$h"
  [ -L "$h/$f" ] || fail "links: legacy symlink replaced"
  echo sentinel > "$WORK/sentinel"; before="$(meta "$WORK/sentinel")"
  ln -sf "$WORK/sentinel" "$h/$f"; warns "links: foreign symlink" init_home_agent_links_safe "$h"; eq "links: sentinel" "$(meta "$WORK/sentinel")" "$before"
  ln -sf /nonexistent "$h/$f"; warns "links: dangling symlink" init_home_agent_links_safe "$h"
  rm "$h/$f"; ln "$WORK/sentinel" "$h/$f"; before="$(meta "$WORK/sentinel")"
  warns "links: hardlink" init_home_agent_links_safe "$h"; eq "links: sentinel" "$(meta "$WORK/sentinel")" "$before"; rm "$h/$f"
done
for slot in .claude .claude.json .claude_setting/claude/skills .config/opencode/AGENTS.md; do
  rm "$h/$slot"; echo real > "$h/$slot"; warns "links: real $slot" init_home_agent_links_safe "$h"; eq "links: real $slot" "$(cat "$h/$slot")" real
  ln -sf /elsewhere "$h/$slot"; warns "links: foreign $slot" init_home_agent_links_safe "$h"; eq "links: foreign $slot" "$(readlink "$h/$slot")" /elsewhere
  rm "$h/$slot"; quiet "links: restored $slot" init_home_agent_links_safe "$h"
done
mkdir "$WORK/nofd"; warns "links: no fdinfo" -p "$NO_FDINFO" init_home_agent_links_safe "$WORK/nofd"
[ -z "$(ls -A "$WORK/nofd")" ] || fail "links: wrote without mnt_id"

export GIT_USER_NAME=Smoke GIT_USER_EMAIL=smoke@example.com
g() { env -u GIT_CONFIG_GLOBAL HOME="$h" git config --global "$@"; }
h="$WORK/git"; mkdir "$h"; quiet "git: new" configure_git_identity_safe "$h"; eq "git: name" "$(g user.name)" Smoke
printf '[core]\n\tpager = mine\n' > "$h/.gitconfig"; chown node:node "$h/.gitconfig"; chmod 0600 "$h/.gitconfig"
quiet "git: existing" configure_git_identity_safe "$h"; eq "git: kept" "$(g core.pager):$(g user.email)" mine:smoke@example.com
eq "git: metadata" "$(stat -c %U:%G:%a "$h/.gitconfig")" node:node:600
printf '[user]\n\tname = root\n' > "$h/.gitconfig"; chown root:root "$h/.gitconfig"; chmod 0644 "$h/.gitconfig"; chown node "$h"
before="$(meta "$h/.gitconfig")"; warns "git: foreign file" -u node configure_git_identity_safe "$h"; eq "git: foreign file" "$(meta "$h/.gitconfig")" "$before"
groupadd smokegrp; usermod -aG smokegrp node; chgrp smokegrp "$h"; chmod 2775 "$h"
chown node:smokegrp "$h/.gitconfig"; quiet "git: supplementary group" -u node configure_git_identity_safe "$h"
eq "git: supplementary group" "$(stat -c %U:%G:%a "$h/.gitconfig"):$(g user.name)" node:smokegrp:644:Smoke
g user.name other; chown node:root "$h/.gitconfig"; before="$(meta "$h/.gitconfig")"
warns "git: unpreservable group" -u node configure_git_identity_safe "$h"; eq "git: unpreservable group" "$(meta "$h/.gitconfig")" "$before"
for kind in symlink hardlink; do
  rm -f "$h/.gitconfig"; echo '[a]' > "$WORK/sentinel"
  if [ "$kind" = symlink ]; then ln -s "$WORK/sentinel" "$h/.gitconfig"; else ln "$WORK/sentinel" "$h/.gitconfig"; fi
  before="$(meta "$WORK/sentinel")"; warns "git: $kind" configure_git_identity_safe "$h"; eq "git: $kind" "$(meta "$WORK/sentinel")" "$before"
done

# GIT_CONFIG_GLOBAL states x .gitconfig x identity, through a real entrypoint.
ln -s "$WORK" "$WORK/via"
for user in root node; do for state in unset empty literal foreign midlink; do for has in yes no; do for ident in yes no; do
  h="$WORK/gs"; rm -rf "$h"; mkdir -p "$h/xdg/git"; printf '[probe]\n\tsrc = xdg\n' > "$h/xdg/git/config"
  [ "$has" = no ] || printf '[probe]\n\tsrc = home\n' > "$h/.gitconfig"
  chown -R "$user:" "$h"
  args=(-u GIT_CONFIG_GLOBAL -u GIT_USER_NAME -u GIT_USER_EMAIL HOME="$h" XDG_CONFIG_HOME="$h/xdg")
  case "$state" in
    empty) args+=(GIT_CONFIG_GLOBAL=) ;; literal) args+=(GIT_CONFIG_GLOBAL="$h/.gitconfig") ;;
    foreign) args+=(GIT_CONFIG_GLOBAL=/etc/codex/requirements.toml) ;; midlink) args+=(GIT_CONFIG_GLOBAL="$WORK/via/gs/.gitconfig") ;;
  esac
  [ "$ident" = no ] || args+=(GIT_USER_NAME=Smoke)
  out="$(gosu "$user" env "${args[@]}" /usr/local/bin/agent-entrypoint sh -c 'git config --global --list >/dev/null 2>&1; echo "list=$?"; v=$(git config --global --get probe.src); echo "get=$?:$v"; echo "var=${GIT_CONFIG_GLOBAL-unset}"; echo "name=$(git config --global --get user.name)"; git config --global probe.w 1' </dev/null 2>"$WORK/err")" || fail "git state $state: $(cat "$WORK/err")"
  label="git state $user/$state/gitconfig=$has/identity=$ident"
  case "$state" in
    unset|literal) ! grep -q GIT_CONFIG_GLOBAL "$WORK/err" || fail "$label: unexpected warning" ;;
    *) grep -q 'warning: ignoring GIT_CONFIG_GLOBAL' "$WORK/err" || fail "$label: missing warning" ;;
  esac
  want_var=unset; [ "$state" != literal ] || want_var="$h/.gitconfig"
  if [ "$has" = yes ]; then want="list=0 get=0:home"
  elif [ "$ident" = yes ]; then want="list=0 get=1:"  # --global reads only ~/.gitconfig once it exists
  elif [ "$state" = literal ]; then want="list=128 get=1:"
  else want="list=0 get=0:xdg"; fi
  want_name=; [ "$ident" = no ] || want_name=Smoke
  eq "$label" "$(echo $out)" "$want var=$want_var name=$want_name"
  want_file="$h/.gitconfig"; if [ "$has$ident" = nono ] && [ "$state" != literal ]; then want_file="$h/xdg/git/config"; fi
  grep -q 'w = 1' "$want_file" || fail "$label: git wrote elsewhere"
done; done; done; done
unset GIT_USER_NAME GIT_USER_EMAIL

if [ "$INSTALL_RTK" = "true" ]; then
  eq "/opt/rtk" "$(stat -c %U:%G:%a /opt/rtk)" root:root:755
  [ -z "$(find /opt/rtk \( ! -user root -o ! -group root -o -type d ! -perm 0755 -o -type f ! -perm 0644 \) -print -quit)" ] || fail "/opt/rtk permissions"
  eq "/opt/rtk files" "$(find /opt/rtk -type f | wc -l)" 9
  ! grep -rq /tmp/rtk-bake /opt/rtk || fail "/opt/rtk leaks build paths"
  ! gosu node touch /opt/rtk/x 2>/dev/null || fail "non-root can write /opt/rtk"
  [ -z "$(find / -xdev -name history.db -path '*rtk*' -print -quit 2>/dev/null)" ] || fail "history.db leaked into the image"
  grep -qx 'consent_date = "1970-01-01T00:00:00Z"' /opt/rtk/config.toml || fail "consent_date is not normalized"

  b="$WORK/bake"; mkdir -p "$b"/{home,config,data,state,cache,tmp,work}
  (cd "$b/work" && env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$b/home" XDG_CONFIG_HOME="$b/config" XDG_DATA_HOME="$b/data" \
    XDG_STATE_HOME="$b/state" XDG_CACHE_HOME="$b/cache" TMPDIR="$b/tmp" PAGER=cat LANG=C.UTF-8 LC_ALL=C.UTF-8 bash -euc '
    rtk telemetry disable; rtk init -g --codex; rtk init -g --copilot; rtk init -g --opencode --auto-patch; rtk init -g --auto-patch') </dev/null >/dev/null 2>&1 || fail "rtk template regeneration failed"
  sed -i 's/^consent_date = .*/consent_date = "1970-01-01T00:00:00Z"/' "$b/config/rtk/config.toml"
  while read -r src dst; do cmp -s "$b/$src" "/opt/rtk/$dst" || fail "RTK template is not reproducible: $dst"; done <<'MAP'
config/rtk/config.toml config.toml
config/rtk/filters.toml filters.toml
home/.codex/RTK.md templates/codex/RTK.md
home/.codex/hooks.json templates/codex/hooks.json
home/.copilot/copilot-instructions.md templates/copilot/copilot-instructions.md
home/.copilot/hooks/rtk-rewrite.json templates/copilot/hooks/rtk-rewrite.json
home/.config/opencode/plugins/rtk.ts templates/opencode/rtk.ts
home/.claude/RTK.md templates/claude/RTK.md
home/.claude/settings.json templates/claude/settings.json
MAP

  mkdir -p "$WORK/tele/rtk"; sed 's/^enabled = false/enabled = true/; s/^consent_given = false/consent_given = true/' /opt/rtk/config.toml > "$WORK/tele/rtk/config.toml"
  tele() { env HOME="$WORK/tele" XDG_DATA_HOME="$WORK/tele/data" "$@" rtk telemetry status </dev/null 2>&1; }
  eq "telemetry default" "${RTK_TELEMETRY_DISABLED:-}" 1
  tele | grep 'RTK_TELEMETRY_DISABLED=1 (blocked)' >/dev/null || fail "telemetry is not blocked by default"
  tele XDG_CONFIG_HOME="$WORK/tele" | grep 'RTK_TELEMETRY_DISABLED=1 (blocked)' >/dev/null || fail "telemetry is not blocked with a custom config"
  tele RTK_TELEMETRY_DISABLED=0 | grep -E '^ *enabled: +no' >/dev/null || fail "image rtk config does not keep telemetry disabled"
  for mode in 0755 0555; do
    chmod "$mode" "$WORK/tele/rtk"; before="$(sha256sum "$WORK/tele/rtk/config.toml")"
    tele RTK_TELEMETRY_DISABLED=0 XDG_CONFIG_HOME="$WORK/tele" | grep -E '^ *enabled: +yes' >/dev/null || fail "custom telemetry setting ignored"
    eq "custom rtk config" "$(sha256sum "$WORK/tele/rtk/config.toml")" "$before"
  done

  # Fresh HOME via a pipe: clean EOF, no warnings, no leftovers, idempotent.
  for user in root node; do
    h="$WORK/rtk-$user"; mkdir "$h"; chown "$user" "$h"
    for round in 1 2; do
      out="$(timeout 30 gosu "$user" env CODING_AGENT_ZOMBIE_FIX=1 HOME="$h" /usr/local/bin/agent-entrypoint true </dev/null 2>&1 | cat)"
      [ -z "$out" ] || fail "RTK $user round $round printed: $out"
      sum="$(tree_sum "$h")"; [ "$round" = 1 ] || eq "RTK idempotent" "$sum" "$prev"; prev="$sum"
    done
    for f in .codex/RTK.md .codex/hooks.json .claude/RTK.md .claude/settings.json .copilot/copilot-instructions.md .copilot/hooks/rtk-rewrite.json .config/opencode/plugins/rtk.ts; do
      [ -s "$h/$f" ] || fail "RTK $user did not install $f"; eq "RTK $f links" "$(stat -c %h "$h/$f")" 1
    done
    eq "RTK codex reference" "$(grep -cxF "@$h/.codex/RTK.md" "$h/.codex/AGENTS.md")" 1
    eq "RTK claude reference" "$(grep -cxF "@RTK.md" "$h/.claude/CLAUDE.md")" 1
  done
  ! ps -eo stat= | grep '^Z' >/dev/null || fail "zombie processes after startup"
  ! pgrep -x rtk >/dev/null || fail "background rtk process after startup"
  node -e 'require("module").stripTypeScriptTypes(require("fs").readFileSync(process.argv[1], "utf8"))' "$h/.config/opencode/plugins/rtk.ts" </dev/null >/dev/null 2>&1 \
    || fail "opencode rtk.ts does not parse"

  # The rtk binary itself; host runtimes loading these hooks need a login and
  # are out of scope for this offline test.
  hook() { printf '%s' "$2" | HOME="$WORK/tele" XDG_DATA_HOME="$WORK/tele/data" rtk hook "$1" 2>&1; }
  payload='{"session_id":"s","turn_id":"t","transcript_path":null,"cwd":"/tmp","hook_event_name":"PreToolUse","model":"m","permission_mode":"default","tool_use_id":"u","tool_name":"Bash","tool_input":{"command":"git status"}}'
  for agent in codex claude; do hook "$agent" "$payload" | grep 'rtk git status' >/dev/null || fail "rtk hook $agent did not rewrite"; done
  hook copilot "$payload" | grep 'rtk git status' >/dev/null || fail "rtk hook copilot (PascalCase) did not rewrite"
  hook copilot '{"cwd":"/tmp","toolName":"bash","toolArgs":"{\"command\":\"git status\"}"}' | grep 'rtk git status' >/dev/null || fail "rtk hook copilot (camelCase) did not rewrite"
  rtk hook opencode --help </dev/null >/dev/null 2>&1 || fail "rtk hook opencode is unavailable"

  COMMON="$COMMON" WORK="$WORK" python3 - <<'PY' || fail "RTK merge fixtures"
import copy, json, os, shutil, stat, subprocess, sys, threading

common, work = os.environ["COMMON"], os.environ["WORK"]
CL, CO, CP = ".claude_setting/claude/settings.json", ".codex/hooks.json", ".copilot/hooks/rtk-rewrite.json"
CP_ENTRY = {"type": "command", "command": "rtk hook copilot", "cwd": ".", "timeout": 5}
failures = []
count = 0


def sync(home, patch="", env=None, user=None):
    script = '. "$0"; if [ -n "$2" ]; then _ca_python() { { _ca_py_prelude; printf "%s\\n" "$2"; cat; } | python3 -I - "$@"; }; P="$2"; fi; h="$1"; set --; sync() { sync_rtk_templates_safe "$h"; }; sync'
    script = script.replace('printf "%s\\n" "$2"', 'printf "%s\\n" "$P"')
    cmd = ["sh", "-c", script, common, home, patch]
    if user:
        cmd = ["gosu", user] + cmd
    e = {k: v for k, v in os.environ.items() if k != "COPILOT_HOME"}
    e.update(env or {})
    r = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True, env=e)
    out = r.stdout + r.stderr
    if r.returncode or "Traceback" in out:
        failures.append(f"sync crashed: {out}")
    return out


def snap(home):
    res = {}
    for root, dirs, files in os.walk(home):
        for n in [""] + dirs + files:
            p = os.path.join(root, n) if n else root
            st = os.lstat(p)
            data = open(p, "rb").read() if stat.S_ISREG(st.st_mode) else None
            res[p] = (st.st_uid, st.st_gid, st.st_mode, st.st_nlink, st.st_mtime_ns, st.st_ctime_ns, data)
    return res


def fresh():
    global count
    count += 1
    home = f"{work}/m{count}"
    os.mkdir(home)
    return home


def put(home, rel, value):
    p = f"{home}/{rel}"
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as fh:
        fh.write(value if isinstance(value, str) else json.dumps(value))
    return p


def check(label, cond, detail=""):
    if not cond:
        failures.append(f"{label} {detail}")


def case(label, rel, doc, expect, merged=None):
    """expect: keep (silent), warn (unchanged + warning) or merge."""
    home = fresh()
    sync(home)
    p = put(home, rel, doc)
    before = snap(home)
    for round in (1, 2):
        out = sync(home)
        if expect in ("keep", "warn"):
            check(label, snap(home) == before, f"round {round}: files changed")
            check(label, bool(out) == (expect == "warn"), f"round {round}: output {out!r}")
        else:
            check(label, not out, f"round {round}: output {out!r}")
            got = json.load(open(p))
            check(label, got == merged, f"round {round}: got {got}")
    shutil.rmtree(home)


def group(*hooks, **extra):
    return {"matcher": "Bash", "hooks": list(hooks), **extra}


def pre(*groups):
    return {"hooks": {"PreToolUse": list(groups)}}


for agent, rel in (("claude", CL), ("codex", CO)):
    r = {"type": "command", "command": f"rtk hook {agent}"}
    own = {"type": "command", "command": "lint", "custom": 1}
    def c(label, doc, expect, merged=None):
        case(f"{agent}: {label}", rel, doc, expect, merged)
    c("equivalent", pre(group(r)), "keep")
    c("equivalent with defaults", pre(group({**r, "timeout": 9, "async": False, "env": {}, "cwd": "."}, own)), "keep")
    c("absolute path", pre(group({"type": "command", "command": f" /usr/local/bin/rtk hook {agent} "})), "keep")
    c("empty object", {}, "merge", pre(group(r)))
    c("keeps other settings", {"model": "x", "hooks": {"PostToolUse": [group(r)], "PreToolUse": [group(own)]}}, "merge",
      {"model": "x", "hooks": {"PostToolUse": [group(r)], "PreToolUse": [group(own, r)]}})
    c("matcher extra key", pre(group(own, note=1)), "merge", pre(group(own, note=1), group(r)))
    c("other matcher", pre({"matcher": "Edit", "hooks": [own]}), "merge", pre({"matcher": "Edit", "hooks": [own]}, group(r)))
    for m in ("Bash|PowerShell", "*", "Edit"):
        c(f"matcher {m}", pre({"matcher": m, "hooks": [r]}), "warn")
    c("no matcher", pre({"hooks": [r]}), "warn")
    for extra in ({"timeout": 2}, {"async": True}, {"if": "Bash(git *)"}, {"once": True}, {"shell": "x"}, {"zzz": 1}, {"env": {"PATH": "/x"}}, {"cwd": "/x"}):
        c(f"customized {extra}", pre(group({**r, **extra})), "warn")
    wrapped = {"type": "command", "command": f"env rtk hook {agent}"}
    c("wrapped", pre(group(wrapped)), "warn")
    c("sh wrapped", pre(group({"type": "command", "command": f"sh -c 'rtk hook {agent}'"})), "warn")
    c("equivalent plus wrapped", pre(group(r, wrapped)), "warn")
    c("duplicate", pre(group(r, r)), "warn")
    c("duplicate groups", pre(group(r), group(r)), "warn")
    c("args []", pre(group({**r, "args": []})), "warn")
    direct = {"type": "command", "command": "rtk", "args": ["hook", agent]}
    c("direct exec", pre(group(direct)), "keep" if agent == "claude" else "warn")
    c("direct exec spaces", pre(group({**direct, "command": " rtk "})), "warn")
    c("direct env", pre(group({**direct, "command": "env", "args": ["rtk", "hook", agent]})), "warn")
    c("direct other args", pre(group({**direct, "args": ["gain"]})), "merge", pre(group({**direct, "args": ["gain"]}, r)))
    for bad in ("{", "[]", '{"a":1,"a":2}', '{"a":NaN}', {"hooks": []}, {"hooks": {"PreToolUse": {}}}, pre("x"), pre({"matcher": 1, "hooks": []}),
                pre({"matcher": "Bash", "hooks": {}}), pre(group("x")), pre(group({"command": "x"})), pre(group({"type": "command"})),
                pre(group(own), group({**own, "timeout": True})), pre(group({**own, "args": "x"})), pre(group({**own, "env": {"a": 1}})), pre(group({**own, "async": "no"})), pre(group({**own, "cwd": 1}))):
        c(f"invalid {str(bad)[:70]}", bad, "warn")
    c("oversized", " " * 1048577 + "{}", "warn")


def cp(*pascal, **extra):
    return {"version": 1, "hooks": {"PreToolUse": list(pascal)}, **extra}


E = CP_ENTRY
own = {"type": "command", "bash": "lint", "x-extra": [1]}
ps = {"type": "command", "powershell": "Write-Output hello"}
def c(label, doc, expect, merged=None):
    case(f"copilot: {label}", CP, doc, expect, merged)
c("equivalent", cp(E), "keep")
c("exec equivalent", cp({"exec": "rtk", "args": ["hook", "copilot"]}), "keep")
c("exec absolute", cp({"exec": "/usr/local/bin/rtk", "args": ["hook", "copilot"], "timeoutSec": 5}), "keep")
c("bash wins", cp({"command": "echo other", "bash": "rtk hook copilot"}), "keep")
c("timeoutSec wins", cp({**E, "timeout": 1, "timeoutSec": 10}), "keep")
c("timeoutSec short", cp({**E, "timeout": 10, "timeoutSec": 1}), "warn")
c("timeout short", cp({**E, "timeout": 1}), "warn")
c("command shadowed by bash", cp({"command": "rtk hook copilot", "bash": "echo other"}), "merge", cp({"command": "rtk hook copilot", "bash": "echo other"}, E))
c("keeps own", cp(own, ps, extra=1), "merge", cp(own, ps, E, extra=1))
c("powershell only", cp(ps), "merge", cp(ps, E))
c("no version", {"hooks": {}}, "merge", cp(E))
c("post event", {"version": 1, "hooks": {"PostToolUse": [E]}}, "merge", {"version": 1, "hooks": {"PostToolUse": [E], "PreToolUse": [E]}})
c("both events", {"version": 1, "hooks": {"PreToolUse": [], "preToolUse": [own]}}, "merge", {"version": 1, "hooks": {"PreToolUse": [E], "preToolUse": [own]}})
for label, doc in {
    "exec spaces": cp({"exec": " rtk ", "args": ["hook", "copilot"]}), "exec single string": cp({"exec": "rtk hook copilot"}),
    "exec env": cp({"exec": "env", "args": ["rtk", "hook", "copilot"]}), "wrapped": cp({"command": "env rtk hook copilot"}),
    "equivalent plus wrapped": cp(E, {"command": "env rtk hook copilot"}), "duplicate": cp(E, E), "unknown key": cp({**E, "zzz": 1}),
    "env": cp({**E, "env": {"PATH": "/x"}}), "cwd": cp({**E, "cwd": "/x"}),
    "camel rtk": {"version": 1, "hooks": {"preToolUse": [E]}}, "camel only": {"version": 1, "hooks": {"preToolUse": [own]}},
    "cross event": {"version": 1, "hooks": {"PreToolUse": [E], "preToolUse": [E]}},
    "exec array": cp({"exec": ["rtk"]}), "exec and shell": cp({"exec": "x", "bash": "y"}), "args only": cp({"args": []}), "empty hook": cp({}),
    "bad bash": cp({"bash": 1}), "bad type": cp({"type": 1, "bash": "x"}), "bad timeout": cp({**own, "timeout": 0}), "bad env": cp({**own, "env": []}),
    "version true": {**cp(), "version": True}, "version 2": {**cp(), "version": 2}, "not a dict": cp("x"), "invalid": "{",
}.items():
    c(label, doc, "warn")

# Other Copilot hook sources: nothing may change, not even directory metadata.
RTK = cp(E)
for label, files, state in (
    ("custom rtk", {".copilot/hooks/custom.json": RTK}, "has_rtk"),
    ("custom wrapped", {".copilot/hooks/custom.json": cp({"command": "env rtk hook copilot"})}, "has_rtk"),
    ("settings rtk, no hooks dir", {".copilot/settings.json": {"hooks": {"PreToolUse": [E]}}}, "has_rtk"),
    ("settings invalid, no hooks dir", {".copilot/settings.json": "{"}, "undeterminable"),
    ("invalid other", {".copilot/hooks/audit.json": "{"}, "undeterminable"),
    ("oversized other", {".copilot/hooks/audit.json": " " * 1048577}, "undeterminable"),
    ("rtk then invalid", {".copilot/hooks/a.json": RTK, ".copilot/hooks/b.json": "{"}, "undeterminable"),
    ("invalid then rtk", {".copilot/hooks/a.json": "{", ".copilot/hooks/b.json": RTK}, "undeterminable"),
    ("65 files", {f".copilot/hooks/{i}.json": cp() for i in range(65)}, "undeterminable"),
):
    for target in (None, RTK, cp()):
        if target is not None and "no hooks dir" in label:
            continue
        home = fresh()
        for rel, doc in files.items():
            put(home, rel, doc)
        if target is not None:
            put(home, CP, target)
        before = snap(f"{home}/.copilot")
        for _ in (1, 2):
            out = sync(home)
            check(f"copilot other: {label}", state in out and snap(f"{home}/.copilot") == before, out)
        shutil.rmtree(home)
home = fresh(); put(home, CP, RTK); os.symlink("/etc/passwd", f"{home}/.copilot/hooks/l.json"); before = snap(f"{home}/.copilot")
check("copilot other: symlink", "undeterminable" in sync(home) and snap(f"{home}/.copilot") == before)
for doc in (cp(own), cp(ps)):
    home = fresh(); put(home, ".copilot/hooks/audit.json", doc); put(home, ".copilot/settings.json", {"theme": "x", "hooks": {}})
    check("copilot other: harmless", sync(home) == "" and json.load(open(f"{home}/{CP}")) == RTK)
home = fresh(); out = sync(home, env={"COPILOT_HOME": f"{home}/elsewhere"})
check("COPILOT_HOME custom", "COPILOT_HOME" in out and not os.path.exists(f"{home}/.copilot") and not os.path.exists(f"{home}/elsewhere"), out)
home = fresh(); check("COPILOT_HOME default", sync(home, env={"COPILOT_HOME": f"{home}/.copilot"}) == "" and os.path.exists(f"{home}/{CP}"))

for doc in ({"version": 2}, cp({"command": "env rtk hook copilot"}), {"version": 1, "hooks": {"preToolUse": []}}):
    home = fresh(); put(home, CP, doc); before = snap(f"{home}/.copilot"); out = sync(home)
    check("copilot rejected target", "warning" in out and snap(f"{home}/.copilot") == before, out)
for rel in (CO, CL, CP):
    for number in ("1e400", "-1e400", "1e-9999999999999999999", "0.12345678901234567890123"):
        case(f"unpreservable {number} in {rel}", rel, '{"custom": %s}' % number, "warn")
    case(f"grows past the read limit: {rel}", rel, json.dumps({"custom": [0] * 200000}, separators=(",", ":")), "warn")
home = fresh(); put(home, CO, '{"custom": %s%s%s}' % ("[" * 800, ",".join(["0"] * 50000), "]" * 800)); before = open(f"{home}/{CO}").read()
out = sync(home, "import atexit, resource\natexit.register(lambda: print('rss', resource.getrusage(resource.RUSAGE_SELF).ru_maxrss))")
check("nested JSON memory", "would exceed" in out and int(out.split("rss ")[1].split()[0]) < 65536 and open(f"{home}/{CO}").read() == before, out)
case("ordinary floats", CO, {"a": 1.5, "b": -2e-7, "c": 1e22}, "merge", {"a": 1.5, "b": -2e-7, "c": 1e22, **pre(group({"type": "command", "command": "rtk hook codex"}))})
home = fresh(); put(home, CO, pre(group({"type": "command", "command": "lint", "timeout": 10 ** 400})))
check("huge integer", sync(home) == "" and os.path.exists(f"{home}/{CP}"))

# Documented limit: a non-cooperating writer between preflight and publish is
# not prevented, but nothing is corrupted and the next start reports it.
home = fresh()
race = f'''
_publish = publish_new_file_noreplace
def publish_new_file_noreplace(dir_fd, name, *a, **k):
    if name == "rtk-rewrite.json":
        with open("{home}/.copilot/hooks/custom.json", "w") as fh: fh.write({json.dumps(json.dumps(RTK))})
    return _publish(dir_fd, name, *a, **k)
'''
check("copilot race", sync(home, race) == "" and os.stat(f"{home}/{CP}").st_nlink == 1)
check("copilot race reported", "has_rtk" in sync(home))

# Static files, foreign owners, and failures while writing.
STATIC = (".codex/RTK.md", ".claude_setting/claude/RTK.md", ".copilot/copilot-instructions.md", ".config/opencode/plugins/rtk.ts")
home = fresh(); sync(home)
for rel in STATIC:
    put(home, rel, "mine\n")
before = snap(home); out = sync(home)
check("static files kept", snap(home) == before and out.count("differs from the image") == 4, out)
home = fresh(); sync(home); shutil.chown(home, "node")
for root, dirs, _ in os.walk(home):
    for d in dirs:
        shutil.chown(f"{root}/{d}", "node")
put(home, CO, {}); put(home, CL, {}); put(home, ".codex/AGENTS.md", "x\n")
for rel in (CO, CL, *STATIC, CP, ".claude_setting/claude/CLAUDE.md"):
    os.chmod(f"{home}/{rel}", 0o644)
before = snap(home); out = sync(home, user="node")
check("foreign files kept", snap(home) == before and out.count("is owned by uid 0") == 3, out)
for label, patch in (
    ("replace fails", "def _bad(*a, **k): raise OSError(5, 'boom')\nos.replace = _bad"),
    ("partial write", "_w = write_all\ndef write_all(fd, data):\n    _w(fd, data[:3]); raise OSError(28, 'full')"),
    ("rename fails", "def rename_noreplace(*a): raise OSError(38, 'no renameat2')"),
    ("budget", "SYNC_BUDGET = 0.0001\n_r = read_bounded_fd\ndef read_bounded_fd(*a):\n    time.sleep(0.2); return _r(*a)"),
    ("budget during write", "SYNC_BUDGET = 0.3\n_w = write_all\ndef write_all(fd, data):\n    _w(fd, data[:3]); time.sleep(3)"),
):
    home = fresh()
    for rel in (CO, CL):
        put(home, rel, {"keep": 1})
    put(home, ".codex/AGENTS.md", "mine\n")
    if label == "rename fails":
        os.remove(f"{home}/{CO}")
    out = sync(home, patch)
    check(label, "warning" in out, out)
    check(label, open(f"{home}/{CL}").read() == '{"keep": 1}' or label == "rename fails")
    check(label, open(f"{home}/.codex/AGENTS.md").read() == "mine\n" or label == "rename fails")
    check(label, not [p for p in snap(home) if ".ca-tmp." in p], "temporary files left")
    check(f"{label}: recovery", sync(home) == "" and os.path.exists(f"{home}/{CP}"))

# Concurrent starts publish each file exactly once, always with one link.
home = fresh(); stop = threading.Event(); links = set()
def watch():
    while not stop.is_set():
        for rel in (CO, CL, CP):
            try: links.add(os.stat(f"{home}/{rel}").st_nlink)
            except OSError: pass
w = threading.Thread(target=watch); w.start()
ts = [threading.Thread(target=sync, args=(home,)) for _ in range(8)]
[t.start() for t in ts]; [t.join() for t in ts]; stop.set(); w.join()
check("concurrent publish", links == {1} and sync(home) == "", str(links))
check("concurrent leftovers", not [p for p in snap(home) if ".ca-tmp." in p])

# Bounded reads must not trust st_size.
prelude = subprocess.run(["sh", "-c", '. "$0"; _ca_py_prelude', common], capture_output=True, text=True).stdout
code = prelude + '''
class Fake:
    st_size = 10
real = os.fstat
for size, source in ((0, "/dev/zero"), (10, "/dev/zero")):
    fd = os.open(source, os.O_RDONLY); Fake.st_size = size; os.fstat = lambda f: Fake
    total = 0; _read = os.read
    def counted(f, n):
        global total
        d = _read(f, n); total += len(d); return d
    os.read = counted
    try: read_bounded_fd(fd); sys.exit("no limit")
    except Unsafe: pass
    os.read = _read
    assert total == MAX_BYTES + 1, total
'''
r = subprocess.run([sys.executable, "-I", "-"], input=code, text=True, capture_output=True)
check("bounded read", r.returncode == 0, r.stderr)

for f in failures:
    print("FAILED:", f[:600], file=sys.stderr)
sys.exit(1 if failures else 0)
PY
else
  for p in /opt/rtk /usr/local/bin/rtk; do
    if [ -e "$p" ] || [ -L "$p" ]; then fail "rtk artifact present without INSTALL_RTK=true: ${p}"; fi
  done
  quiet "rtk disabled" initialize_rtk "$WORK"
fi

eq "protected trees" "$(for d in /opt/codex /etc/codex /opt/rtk /opt/coding-agent; do [ ! -d "$d" ] || tree_sum "$d"; done)" "$protected_before"

echo "smoke-test: OK"
SMOKE
