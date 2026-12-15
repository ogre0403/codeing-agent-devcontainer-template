#!/bin/bash

set -eu

# shellcheck source=lib/common.sh
. /usr/local/lib/coding-agent/common.sh
common_init "$@"

export XDG_CACHE_HOME="${XDG_CACHE_HOME:-/opt/nvim-cache}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-/opt/nvim-data}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-/opt/nvim-state}"
mkdir -p "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true
chmod 0777 "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" 2>/dev/null || true

HOST_PROJECT_PATH="${HOST_PROJECT_PATH:-}"

args=()
for arg in "$@"; do
    if [ -n "$HOST_PROJECT_PATH" ] && [[ "$arg" == "$HOST_PROJECT_PATH" || "$arg" == "$HOST_PROJECT_PATH"/* ]]; then
        arg="${WORKSPACE_FOLDER}${arg#"$HOST_PROJECT_PATH"}"
    fi
    args+=("$arg")

done

# Start Neovim with no path argument for an alias with no file/directory.
# This leaves Neovim on its welcome page instead of opening the workspace
# directory in the file explorer. The working directory remains /workspaces.
if [ "${#args[@]}" -eq 0 ]; then
    cd "$WORKSPACE_FOLDER"
fi

# Run Neovim inside tmux so OSC 52 clipboard sequences can pass through to the
# host terminal (allow-passthrough is enabled in the repo-managed tmux config).
nvim_command=""
printf -v nvim_command '%q ' nvim "${args[@]}"

# Use a private tmux config for the Neovim session. Hiding tmux's status line
# keeps the editor visually full-screen. The normal container tmux config stays
# unchanged for other tmux sessions.
nvim_tmux_conf="$(mktemp)"
_tmux_src="${HOME:-/root}/.tmux.conf"
if [ ! -f "$_tmux_src" ] && [ -f /root/.tmux.conf ]; then
    _tmux_src=/root/.tmux.conf
fi
cp "$_tmux_src" "$nvim_tmux_conf"
cat >> "$nvim_tmux_conf" <<'EOF'
set -g status off
set-option -sg escape-time 10
set-option -g focus-events on
EOF

if tmux -f "$nvim_tmux_conf" new-session \
    -s "nvim-$$" \
    "exec ${nvim_command% }"; then
    status=0
else
    status=$?
fi

rm -f "$nvim_tmux_conf"
exit "$status"
