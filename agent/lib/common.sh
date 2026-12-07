#!/bin/sh

# Shared runtime initialization for all agent entrypoints.
# Keep entrypoint scripts limited to the behavior unique to each entrypoint.

common_init() {
    export TERM="${TERM:-xterm-256color}"
    export WORKSPACE_FOLDER="${WORKSPACE_FOLDER:-/workspace}"

    mkdir -p /root/.agents/skills /root/.config/openspec
    mkdir -p /root/.claude_setting/claude
    ln -sfn /root/.claude_setting/claude /root/.claude
    ln -sfn /root/.claude_setting/.claude.json /root/.claude.json
    ln -sfn /root/.agents/skills /root/.claude/skills

    configure_git_identity
    configure_git_credentials
    initialize_rtk
    patch_herdr_wrapper
}

configure_git_identity() {
    if [ -n "${GIT_USER_NAME:-}" ]; then
        git config --global user.name "${GIT_USER_NAME}"
    fi
    if [ -n "${GIT_USER_EMAIL:-}" ]; then
        git config --global user.email "${GIT_USER_EMAIL}"
    fi
}

configure_git_credentials() {
    # Only take over credential prompting when a token is actually provided;
    # otherwise leave the user's existing Git configuration untouched.
    if [ -n "${GIT_TOKEN:-}" ]; then
        export GIT_ASKPASS=/usr/local/bin/git-askpass
        export GIT_TERMINAL_PROMPT=0
    fi
}

initialize_rtk() {
    if ! command -v rtk >/dev/null 2>&1; then
        return 0
    fi

    rtk telemetry disable
    rtk init -g --codex
    rtk init -g --copilot
    rtk init -g --opencode --auto-patch
    rtk init -g --auto-patch
}

patch_herdr_wrapper() {
    # A volume-mounted wrapper at /root/.local/bin/herdr (created by `rtk init`)
    # may unconditionally overwrite XDG_CONFIG_HOME/HERDR_CONFIG_PATH, breaking
    # the /opt/herdr socket contract. Patch it to be conditional if needed.
    if [ -f /root/.local/bin/herdr ]; then
        if grep -q 'export XDG_CONFIG_HOME="$HOME/.config"' /root/.local/bin/herdr 2>/dev/null; then
            cat > /root/.local/bin/herdr <<'WRAPPER_EOF'
#!/bin/sh
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export HERDR_CONFIG_PATH="${HERDR_CONFIG_PATH:-$HOME/.config/herdr/config.toml}"
if [ -n "${HERDR_SOCKET_PATH:-}" ]; then
    export HERDR_SOCKET_PATH="${HERDR_SOCKET_PATH:-$HOME/.config/herdr/herdr.sock}"
fi
exec /usr/local/bin/herdr "$@"
WRAPPER_EOF
            chmod 0755 /root/.local/bin/herdr
        fi
    fi
}
