#!/bin/sh

# Headless Herdr server plus SSH entrypoint.
#
# Another machine's Herdr client reaches this container with
# `herdr machine add`, which uses OpenSSH. The entrypoint therefore starts a
# detached Herdr server, then hands PID 1 to sshd. Keeping sshd as PID 1 means
# a later `herdr server stop` only stops the server and never the container.

set -eu

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh

# --- host-user mapping (CODING_AGENT_AS_HOST_USER) -------------------------
# sshd must stay root (needs to manage /etc/ssh host keys and run as PID 1),
# but the herdr server and workspace files should run as the host user when
# requested.  So we prepare the host user without re-exec (keep root for sshd
# setup), then launch the herdr server via gosu as that user.
#
# We flag KEEP_ROOT so common_init's setup_host_user() won't exec.
if _is_host_user_enabled 2>/dev/null; then
    export CODING_AGENT_KEEP_ROOT=true
fi
common_init "$@"
unset CODING_AGENT_KEEP_ROOT 2>/dev/null || true

# If host-user mode was requested but common_init didn't yet create the user
# (e.g. HOST_UID was empty at that point), try once more now that all env is
# settled. This is a no-op if already prepared.
if _is_host_user_enabled 2>/dev/null; then
    # prepare_host_user is idempotent and will not re-exec
    if [ "$(id -u)" = "0" ] && ! id "${HOST_USER:-coding-agent}" >/dev/null 2>&1; then
        prepare_host_user "$@" 2>/dev/null || true
    fi
    # Log outcome for debugging
    if id "${HOST_USER:-coding-agent}" >/dev/null 2>&1; then
        echo "herdr-remote-entrypoint: host user ${HOST_USER:-coding-agent} ($(id -u "${HOST_USER:-coding-agent}" 2>/dev/null || echo "?"):$(id -g "${HOST_USER:-coding-agent}" 2>/dev/null || echo "?")) prepared, sshd stays root, herdr will run as ${HOST_USER:-coding-agent}" >&2
    else
        echo "herdr-remote-entrypoint: CODING_AGENT_AS_HOST_USER set but host user not created (HOST_UID=${HOST_UID:-empty}), falling back to root" >&2
    fi
fi

export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/opt/nvim-cache}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-/opt/nvim-data}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-/opt/nvim-state}"
export HERDR_CONFIG_PATH="${HERDR_CONFIG_PATH:-/opt/herdr/config.toml}"

config_dir="$(dirname "$HERDR_CONFIG_PATH")"
mkdir -p "$config_dir"
mkdir -p "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true
chmod 0777 "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true

# A persistent /opt/herdr volume can contain sockets from the previous
# container. They are not valid in the new PID/network namespace.
rm -f "$config_dir"/*.sock 2>/dev/null || true

# Pre-fix volume perms before common_init so prepare_host_user's check
# sees /opt/herdr as already 0777 and won't trigger heavy chmod -R on nvim dirs.
if [ -d "$config_dir" ]; then
    # Only quick chmod, no recursion, to avoid blocking startup
    if ! _has_other_w 2>/dev/null; then
        # _has_other_w may not be defined yet (defined in common.sh after), do inline check
        _perm=$(stat -c %a "$config_dir" 2>/dev/null || echo 000)
        _other=$(printf "%s" "$_perm" | tail -c1)
        case "$_other" in 2|3|6|7) ;; *) chmod 0777 "$config_dir" 2>/dev/null || true ;; esac
        unset _perm _other
    else
        _has_other_w "$config_dir" 2>/dev/null || chmod 0777 "$config_dir" 2>/dev/null || true
    fi
    chmod 0777 /opt 2>/dev/null || true
    # If host-user mode, ensure ownership is correct for immediate herdr start (before prepare's full chown)
    if _is_host_user_enabled 2>/dev/null && [ -n "${HOST_UID:-}" ]; then
        chown "${HOST_UID}:${HOST_GID:-$HOST_UID}" "$config_dir" 2>/dev/null || true
    fi
fi

if ! command -v sshd >/dev/null 2>&1; then
    echo "herdr-remote-entrypoint: sshd is not installed." >&2
    echo "Rebuild the image with INSTALL_SSHD=true (see scripts/herdr-machine.sh)." >&2
    exit 1
fi
if ! command -v /usr/local/bin/herdr >/dev/null 2>&1; then
    echo "herdr-remote-entrypoint: herdr is not installed." >&2
    echo "Rebuild the image with INSTALL_HERDR=true." >&2
    exit 1
fi

# Wrapper patch is now handled in common.sh (patch_herdr_wrapper) for both
# /root and $HOME locations.

# --- sshd -----------------------------------------------------------------
mkdir -p /run/sshd
# Host keys persist when /etc/ssh is backed by a volume. The image deliberately
# ships without host keys so each deployment generates unique ones.
ssh-keygen -A >/dev/null 2>&1

_ssh_home="${HOME:-/root}"
mkdir -p "$_ssh_home/.ssh"
chmod 700 "$_ssh_home/.ssh"
# Keep /root/.ssh in sync for backward compatibility when HOME is different.
if [ "$_ssh_home" != "/root" ]; then
    mkdir -p /root/.ssh
    chmod 700 /root/.ssh 2>/dev/null || true
fi

if [ -n "${SSH_AUTHORIZED_KEYS:-}" ]; then
    printf '%s\n' "$SSH_AUTHORIZED_KEYS" > "$_ssh_home/.ssh/authorized_keys"
    if [ "$_ssh_home" != "/root" ]; then
        cp -a "$_ssh_home/.ssh/authorized_keys" /root/.ssh/authorized_keys 2>/dev/null || true
    fi
elif [ ! -f "$_ssh_home/.ssh/authorized_keys" ]; then
    # Also accept a read-only bind mount of the host's ~/.ssh directory.
    if [ -f /host-ssh/authorized_keys ]; then
        cat /host-ssh/authorized_keys > "$_ssh_home/.ssh/authorized_keys"
    else
        for key in /host-ssh/*.pub; do
            [ -f "$key" ] || continue
            cat "$key" >> "$_ssh_home/.ssh/authorized_keys"
        done
    fi
    if [ "$_ssh_home" != "/root" ] && [ -f "$_ssh_home/.ssh/authorized_keys" ]; then
        cp -a "$_ssh_home/.ssh/authorized_keys" /root/.ssh/authorized_keys 2>/dev/null || true
    fi
fi

if [ ! -s "$_ssh_home/.ssh/authorized_keys" ] && [ ! -s /root/.ssh/authorized_keys ]; then
    echo "herdr-remote-entrypoint: no SSH authorized keys configured." >&2
    echo "Set SSH_AUTHORIZED_KEYS, mount /root/.ssh/authorized_keys, or mount" >&2
    echo "the host's public keys under /host-ssh." >&2
    exit 1
fi
chmod 600 "$_ssh_home/.ssh/authorized_keys" 2>/dev/null || true
chmod 600 /root/.ssh/authorized_keys 2>/dev/null || true
# When host-user mode is active, ensure the host user can also SSH in.
# Herdr itself connects as root, but some users expect to `ssh coding-agent@host`.
if _is_host_user_enabled 2>/dev/null && [ -n "${HOST_USER:-}" ] && [ "$_ssh_home" != "/root" ]; then
    _host_ssh_home="${HOST_HOME:-/home/$HOST_USER}"
    if [ "$_ssh_home" != "$_host_ssh_home" ]; then
        mkdir -p "$_host_ssh_home/.ssh" 2>/dev/null || true
        if [ ! -f "$_host_ssh_home/.ssh/authorized_keys" ] && [ -f "$_ssh_home/.ssh/authorized_keys" ]; then
            cp -a "$_ssh_home/.ssh/authorized_keys" "$_host_ssh_home/.ssh/authorized_keys" 2>/dev/null || true
        fi
        chmod 700 "$_host_ssh_home/.ssh" 2>/dev/null || true
        chmod 600 "$_host_ssh_home/.ssh/authorized_keys" 2>/dev/null || true
        chown -R "${HOST_UID:-$(id -u "$HOST_USER" 2>/dev/null || echo 0)}:${HOST_GID:-$(id -g "$HOST_USER" 2>/dev/null || echo 0)}" "$_host_ssh_home/.ssh" 2>/dev/null || true
    fi
    # Also allow the host user via sshd_config if needed
    _allow_host_user="$HOST_USER"
else
    _allow_host_user=""
fi

# Debian's sshd_config includes sshd_config.d first, so these values win over
# the packaged defaults. SetEnv is what makes non-interactive SSH commands
# (the ones Herdr runs) find the same config and plugins as the image.
mkdir -p /etc/ssh/sshd_config.d
# PermitRootLogin must stay enabled for Herdr's `machine add` (it SSHs as root).
# When host-user mode is on, also allow the host user for convenience.
if [ -n "${_allow_host_user:-}" ]; then
    # AllowUsers is additive — include root and the host user
    printf '%s\n' "AllowUsers root ${_allow_host_user}" > /etc/ssh/sshd_config.d/99-herdr-allowusers.conf
fi
cat > /etc/ssh/sshd_config.d/99-herdr-remote.conf <<EOF
PermitRootLogin prohibit-password
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
AllowAgentForwarding yes
X11Forwarding no
SetEnv HERDR_CONFIG_PATH=${HERDR_CONFIG_PATH} XDG_CONFIG_HOME=${XDG_CONFIG_HOME} XDG_CACHE_HOME=${XDG_CACHE_HOME} XDG_DATA_HOME=${XDG_DATA_HOME} XDG_STATE_HOME=${XDG_STATE_HOME} LANG=C.UTF-8 LANGUAGE=C.UTF-8 LC_ALL=C.UTF-8
EOF

/usr/sbin/sshd -t

# --- herdr server ---------------------------------------------------------
# Start the server detached from this shell. `herdr machine add` may stop and
# restart the server while it prepares the machine; that must not take down
# the container or the SSH connection it is using.
if [ -d "${WORKSPACE_FOLDER:-}" ]; then
    cd "$WORKSPACE_FOLDER"
elif [ -d "$_ssh_home" ]; then
    cd "$_ssh_home"
else
    cd /root
fi

# Ensure workspace is accessible for host user
if _is_host_user_enabled 2>/dev/null && [ -n "${HOST_UID:-}" ]; then
    # Fix ownership of the specific workspace dir (bind-mount from host may be root-owned if previously used without host-user)
    if [ -d "${WORKSPACE_FOLDER:-}" ]; then
        chown "${HOST_UID}:${HOST_GID:-$HOST_UID}" "${WORKSPACE_FOLDER}" 2>/dev/null || true
        chown "${HOST_UID}:${HOST_GID:-$HOST_UID}" "$(dirname "${WORKSPACE_FOLDER}")" 2>/dev/null || true
    fi
    # Ensure herdr plugin workspace cache is writable
    if [ -d /opt/herdr ]; then
        chown -R "${HOST_UID}:${HOST_GID:-$HOST_UID}" /opt/herdr 2>/dev/null || chmod -R 0777 /opt/herdr 2>/dev/null || true
    fi
fi

# Decide which user should run the herdr server:
# - If host-user mode is enabled and the host user exists, run as that user via gosu.
#   This makes files in /workspaces owned by HOST_UID:GID, matching host.
# - Otherwise run as root (previous behaviour).
_herdr_user=""
if _is_host_user_enabled 2>/dev/null && [ -n "${HOST_USER:-}" ] && id "$HOST_USER" >/dev/null 2>&1; then
    if command -v gosu >/dev/null 2>&1; then
        _herdr_user="$HOST_USER"
    else
        echo "herdr-remote-entrypoint: gosu not found, cannot drop to host user, falling back to root" >&2
    fi
fi

_start_herdr_server() {
    # $1 = user (empty = root)
    _run_user="$1"
    # Truncate previous log so we don't show stale errors on fallback retry
    : >"$config_dir/herdr-server.out" 2>/dev/null || true
    if [ -n "$_run_user" ]; then
        echo "herdr-remote-entrypoint: starting herdr server as $_run_user (sshd remains root, HOME=$HOME, XDG_CONFIG_HOME=$XDG_CONFIG_HOME)" >&2
        _host_gid="$(id -g "$_run_user" 2>/dev/null || echo "")"
        # Log for debugging permission issues
        ls -ld "$config_dir" "${WORKSPACE_FOLDER:-}" 2>&1 | while IFS= read -r line; do echo "herdr-remote-entrypoint: perms: $line" >&2; done || true
        id "$_run_user" >&2 || true
        if [ -n "$_host_gid" ] && [ "$_host_gid" != "0" ]; then
            setsid gosu "${_run_user}:${_host_gid}" /usr/local/bin/herdr server </dev/null >>"$config_dir/herdr-server.out" 2>&1 &
        else
            setsid gosu "$_run_user" /usr/local/bin/herdr server </dev/null >>"$config_dir/herdr-server.out" 2>&1 &
        fi
    else
        echo "herdr-remote-entrypoint: starting herdr server as root" >&2
        setsid /usr/local/bin/herdr server </dev/null >>"$config_dir/herdr-server.out" 2>&1 &
    fi
    echo "$!"
}

_wait_for_socket() {
    _pid="$1"
    i=0
    while [ ! -S "$config_dir/herdr.sock" ] && [ "$i" -lt 100 ]; do
        if ! kill -0 "$_pid" 2>/dev/null; then
            echo "herdr-remote-entrypoint: herdr server (pid $_pid) exited during startup" >&2
            echo "herdr-remote-entrypoint: --- herdr-server.out ---" >&2
            tail -n 100 "$config_dir/herdr-server.out" >&2 || true
            echo "herdr-remote-entrypoint: --- end ---" >&2
            return 1
        fi
        sleep 0.1
        i=$((i + 1))
    done
    if [ ! -S "$config_dir/herdr.sock" ]; then
        echo "herdr-remote-entrypoint: herdr server did not create its socket within 10s" >&2
        echo "herdr-remote-entrypoint: --- herdr-server.out ---" >&2
        tail -n 100 "$config_dir/herdr-server.out" >&2 || true
        echo "herdr-remote-entrypoint: --- ls -la $config_dir ---" >&2
        ls -la "$config_dir" >&2 || true
        echo "herdr-remote-entrypoint: --- id & perms ---" >&2
        id >&2 || true
        if [ -n "${_herdr_user:-}" ]; then id "$_herdr_user" >&2 || true; fi
        return 1
    fi
    return 0
}

# First try as host user (if enabled), fallback to root on failure
server_pid=""
if [ -n "$_herdr_user" ]; then
    server_pid="$(_start_herdr_server "$_herdr_user")"
    if ! _wait_for_socket "$server_pid"; then
        echo "herdr-remote-entrypoint: host-user launch failed, killing pid $server_pid and retrying as root" >&2
        kill "$server_pid" 2>/dev/null || true
        sleep 0.5
        rm -f "$config_dir/herdr.sock" "$config_dir"/*.sock 2>/dev/null || true
        _herdr_user=""
        server_pid="$(_start_herdr_server "")"
        if ! _wait_for_socket "$server_pid"; then
            echo "herdr-remote-entrypoint: even root launch failed" >&2
            exit 1
        fi
        echo "herdr-remote-entrypoint: WARNING: running herdr as root due to host-user failure; workspace files may be root-owned" >&2
    fi
else
    server_pid="$(_start_herdr_server "")"
    if ! _wait_for_socket "$server_pid"; then
        exit 1
    fi
fi

# Fix socket ownership so both root (sshd) and host user (herdr) can access it.
# Keep 0777 (not 770) so next restart's prepare_host_user won't trigger heavy chmod.
if [ -n "${_herdr_user:-}" ]; then
    chown "${_herdr_user}:${_host_gid:-$(id -g "$_herdr_user" 2>/dev/null || echo 0)}" "$config_dir/herdr.sock" 2>/dev/null || true
    chmod 0777 "$config_dir" 2>/dev/null || true
fi

echo "herdr-remote-entrypoint: herdr server ready (pid $server_pid, socket $config_dir/herdr.sock), handing off to sshd" >&2

# --- sshd stays in the foreground -----------------------------------------
exec /usr/sbin/sshd -D -e
