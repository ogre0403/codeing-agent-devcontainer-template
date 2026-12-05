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
