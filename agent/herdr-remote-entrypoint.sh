#!/bin/sh

# Headless Herdr server plus SSH entrypoint.
#
# Another machine's Herdr client reaches this container with
# `herdr machine add`, which uses OpenSSH. The entrypoint therefore starts a
# detached Herdr server, then hands PID 1 to sshd. Keeping sshd as PID 1 means
# a later `herdr server stop` only stops the server and never the container.

set -eu

# Remote machine always runs as root (needs to manage /etc/ssh host keys and
# run sshd as PID 1). Do not drop to host user even if requested.
unset CODING_AGENT_AS_HOST_USER

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh
common_init "$@"

export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
export HERDR_CONFIG_PATH="${HERDR_CONFIG_PATH:-/opt/herdr/config.toml}"

config_dir="$(dirname "$HERDR_CONFIG_PATH")"
mkdir -p "$config_dir"

# A persistent /opt/herdr volume can contain sockets from the previous
# container. They are not valid in the new PID/network namespace.
rm -f "$config_dir"/*.sock 2>/dev/null || true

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

# Debian's sshd_config includes sshd_config.d first, so these values win over
# the packaged defaults. SetEnv is what makes non-interactive SSH commands
# (the ones Herdr runs) find the same config and plugins as the image.
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/99-herdr-remote.conf <<EOF
PermitRootLogin prohibit-password
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
AllowAgentForwarding yes
X11Forwarding no
SetEnv HERDR_CONFIG_PATH=${HERDR_CONFIG_PATH} XDG_CONFIG_HOME=${XDG_CONFIG_HOME} LANG=C.UTF-8 LANGUAGE=C.UTF-8 LC_ALL=C.UTF-8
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

setsid /usr/local/bin/herdr server </dev/null >>"$config_dir/herdr-server.out" 2>&1 &
server_pid=$!
i=0
while [ ! -S "$config_dir/herdr.sock" ] && [ "$i" -lt 100 ]; do
    if ! kill -0 "$server_pid" 2>/dev/null; then
        echo "herdr-remote-entrypoint: herdr server exited during startup" >&2
        tail -n 50 "$config_dir/herdr-server.out" >&2 || true
        exit 1
    fi
    sleep 0.1
    i=$((i + 1))
done
if [ ! -S "$config_dir/herdr.sock" ]; then
    echo "herdr-remote-entrypoint: herdr server did not create its socket" >&2
    tail -n 50 "$config_dir/herdr-server.out" >&2 || true
    exit 1
fi

# --- sshd stays in the foreground -----------------------------------------
exec /usr/sbin/sshd -D -e
