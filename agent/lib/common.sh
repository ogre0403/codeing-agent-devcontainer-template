#!/bin/sh

# Shared runtime initialization for all agent entrypoints.
# Keep entrypoint scripts limited to the behavior unique to each entrypoint.

_is_host_user_enabled() {
    case "${CODING_AGENT_AS_HOST_USER:-}" in
        true|1|yes|TRUE|YES|True|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

prepare_host_user() {
    # Create/modify host user and fix permissions without dropping privileges.
    # Unlike setup_host_user(), this does not re-exec via gosu — caller stays as root.
    # Used by herdr-remote-entrypoint where sshd must remain root.
    if ! _is_host_user_enabled; then
        return 0
    fi

    # Already non-root — nothing to do.
    if [ "$(id -u)" != "0" ]; then
        return 0
    fi

    if [ -z "${HOST_UID:-}" ]; then
        echo "coding-agent: CODING_AGENT_AS_HOST_USER is set but HOST_UID is empty, skipping user mapping" >&2
        return 0
    fi

    # Do not create mapping for root itself.
    if [ "$HOST_UID" = "0" ]; then
        return 0
    fi

    HOST_GID=${HOST_GID:-$HOST_UID}
    HOST_USER=${HOST_USER:-coding-agent}
    HOST_HOME=${HOST_HOME:-/home/$HOST_USER}

    # Validate numeric UID/GID.
    case "$HOST_UID" in
        ''|*[!0-9]*) echo "coding-agent: invalid HOST_UID: $HOST_UID" >&2; return 0 ;;
    esac
    case "$HOST_GID" in
        ''|*[!0-9]*) echo "coding-agent: invalid HOST_GID: $HOST_GID" >&2; return 0 ;;
    esac

    # --- handle existing UID conflict (base image has `node` with uid 1000) ---
    existing_user=$(getent passwd "$HOST_UID" | cut -d: -f1 2>/dev/null || true)
    if [ -n "$existing_user" ] && [ "$existing_user" != "$HOST_USER" ]; then
        # An image user already occupies HOST_UID (e.g. `node` on node:20).
        # Reuse it by renaming to HOST_USER and fixing its home/shell.
        # Rename user
        usermod -l "$HOST_USER" "$existing_user" 2>/dev/null || true
        # Rename its primary group if it matches the old username
        existing_gid=$(getent passwd "$HOST_USER" | cut -d: -f4 2>/dev/null || true)
        if [ -n "$existing_gid" ]; then
            old_group=$(getent group "$existing_gid" | cut -d: -f1 2>/dev/null || true)
            if [ "$old_group" = "$existing_user" ]; then
                groupmod -n "$HOST_USER" "$old_group" 2>/dev/null || true
            fi
        fi
        # Fix home directory and shell (move contents if needed)
        usermod -d "$HOST_HOME" -m -s /bin/zsh "$HOST_USER" 2>/dev/null || \
        usermod -d "$HOST_HOME" -m -s /bin/bash "$HOST_USER" 2>/dev/null || \
        usermod -d "$HOST_HOME" -m "$HOST_USER" 2>/dev/null || true
        mkdir -p "$HOST_HOME"
    else
        # --- create group ---
        if ! getent group "$HOST_GID" >/dev/null 2>&1; then
            if getent group "$HOST_USER" >/dev/null 2>&1; then
                groupadd -g "$HOST_GID" "hostgroup-$HOST_GID" 2>/dev/null || true
            else
                groupadd -g "$HOST_GID" "$HOST_USER" 2>/dev/null || groupadd "$HOST_USER" 2>/dev/null || true
            fi
        fi
        host_group=$(getent group "$HOST_GID" | cut -d: -f1 2>/dev/null || true)
        if [ -z "$host_group" ]; then
            host_group=$(getent group "$HOST_USER" | cut -d: -f1 2>/dev/null || true)
        fi
        if [ -z "$host_group" ]; then
            host_group="$HOST_USER"
        fi

        # --- create user ---
        if ! id "$HOST_USER" >/dev/null 2>&1; then
            useradd -m -u "$HOST_UID" -g "$host_group" -s /bin/zsh -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || \
            useradd -m -u "$HOST_UID" -g "$HOST_GID" -s /bin/zsh -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || \
            useradd -m -u "$HOST_UID" -s /bin/zsh -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || \
            useradd -m -u "$HOST_UID" -s /bin/bash -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || true
        else
            # User already exists (same name, different UID) — fix its UID/GID/home
            usermod -u "$HOST_UID" -g "$HOST_GID" -d "$HOST_HOME" -m -s /bin/zsh "$HOST_USER" 2>/dev/null || \
            usermod -u "$HOST_UID" -d "$HOST_HOME" -m "$HOST_USER" 2>/dev/null || true
        fi
    fi

    if ! id "$HOST_USER" >/dev/null 2>&1; then
        echo "coding-agent: failed to create host user $HOST_USER ($HOST_UID:$HOST_GID)" >&2
        return 0
    fi

    # --- docker group ---
    target_docker_gid="${HOST_DOCKER_GID:-}"
    if [ -z "$target_docker_gid" ] && [ -S /var/run/docker.sock ]; then
        target_docker_gid=$(stat -c %g /var/run/docker.sock 2>/dev/null || stat -f %g /var/run/docker.sock 2>/dev/null || echo "")
    fi
    if [ -n "$target_docker_gid" ] && [ "$target_docker_gid" != "0" ]; then
        case "$target_docker_gid" in
            ''|*[!0-9]*) ;;
            *)
                if ! getent group "$target_docker_gid" >/dev/null 2>&1; then
                    groupadd -g "$target_docker_gid" hostdocker 2>/dev/null || true
                fi
                docker_group=$(getent group "$target_docker_gid" | cut -d: -f1 2>/dev/null || true)
                if [ -n "$docker_group" ]; then
                    usermod -aG "$docker_group" "$HOST_USER" 2>/dev/null || true
                fi
                ;;
        esac
    fi

    # --- prepare HOME ---
    mkdir -p "$HOST_HOME"

    # Copy skeleton dotfiles from /root if this is the first run for this HOME.
    # /root is the baked image HOME; new host user should inherit its config.
    for dotfile in .zshrc .profile .zprofile .zshenv .tmux.conf; do
        if [ -e "/root/$dotfile" ] && [ ! -e "$HOST_HOME/$dotfile" ]; then
            cp -a "/root/$dotfile" "$HOST_HOME/$dotfile" 2>/dev/null || true
        fi
    done
    if [ -d /root/.oh-my-zsh ] && [ ! -d "$HOST_HOME/.oh-my-zsh" ]; then
        cp -a /root/.oh-my-zsh "$HOST_HOME/.oh-my-zsh" 2>/dev/null || true
    fi

    # Fix hardcoded /root paths in copied dotfiles (e.g. ZSH="/root/.oh-my-zsh" breaks when /root is 700).
    for rcfile in "$HOST_HOME/.zshrc" "$HOST_HOME/.profile" "$HOST_HOME/.zprofile" "$HOST_HOME/.zshenv"; do
        if [ -f "$rcfile" ] && grep -q "/root/" "$rcfile" 2>/dev/null; then
            sed -i "s|/root/.oh-my-zsh|$HOST_HOME/.oh-my-zsh|g" "$rcfile" 2>/dev/null || true
            sed -i "s|/root/.local|$HOST_HOME/.local|g" "$rcfile" 2>/dev/null || true
            sed -i "s|/root/.opencode|$HOST_HOME/.opencode|g" "$rcfile" 2>/dev/null || true
        fi
    done

    # Ensure git global config (pager, aliases) is available for host user.
    if [ -f /root/.gitconfig ] && [ ! -f "$HOST_HOME/.gitconfig" ]; then
        cp -a /root/.gitconfig "$HOST_HOME/.gitconfig" 2>/dev/null || true
    fi
    # Also ensure git safe.directory for the new owner (avoids dubious ownership error).
    if [ -f "$HOST_HOME/.gitconfig" ]; then
        # Ensure pager/alias from image are present even if user had an old .gitconfig from volume
        if ! grep -q "alias.*st" "$HOST_HOME/.gitconfig" 2>/dev/null; then
            git config --file "$HOST_HOME/.gitconfig" alias.st status 2>/dev/null || true
            git config --file "$HOST_HOME/.gitconfig" alias.br branch 2>/dev/null || true
            git config --file "$HOST_HOME/.gitconfig" color.ui auto 2>/dev/null || true
            git config --file "$HOST_HOME/.gitconfig" core.pager delta 2>/dev/null || true
            git config --file "$HOST_HOME/.gitconfig" delta.side-by-side true 2>/dev/null || true
            git config --file "$HOST_HOME/.gitconfig" worktree.useRelativePaths true 2>/dev/null || true
        fi
    fi

    # Ensure expected directories exist (they may be named volumes mounted at HOST_HOME).
    # 盤點所有工具在 host-user 模式下會寫入的 HOME 子路徑，統一預建並修正權限，避免 nvim/opencode/codex 等在 herdr pane 中因 .cache/.local 無法寫入而報錯。
    mkdir -p "$HOST_HOME/.cache" "$HOST_HOME/.local/bin" "$HOST_HOME/.local/share" "$HOST_HOME/.config" \
             "$HOST_HOME/.agents/skills" "$HOST_HOME/.claude_setting" "$HOST_HOME/.codex" "$HOST_HOME/.opencode" \
             "$HOST_HOME/.local/share/nvim" "$HOST_HOME/.local/state" \
             "$HOST_HOME/.config/opencode" "$HOST_HOME/.config/nvim" 2>/dev/null || true
    # nvim cache 預設為 $HOME/.cache/nvim，若沿用 /opt 需另外建 XDG_CACHE_HOME
    mkdir -p /opt/nvim-cache 2>/dev/null || true
    chmod 0777 /opt/nvim-cache 2>/dev/null || true
    # Ensure XDG dirs for nvim/opencode are writable
    mkdir -p /opt/nvim-data /opt/nvim-state /opt/opencode /opt/codex /opt/herdr /opt/git-graph /opt/venv 2>/dev/null || true
    chmod 0777 /opt/nvim-data /opt/nvim-state /opt/nvim-cache /opt/git-graph 2>/dev/null || true
    # /opt/venv 為共用 venv，需確保一般 user 可讀寫（pip install），避免重蹈 nvim-data 權限問題
    if [ -d /opt/venv ]; then chmod 0777 /opt/venv 2>/dev/null || true; fi
    # /opt 本身需 0777，否則 host-user 無法在 XDG_CONFIG_HOME=/opt 下新建 git-graph 等子目錄（git-igitt 會 Permission denied）
    chmod 0777 /opt 2>/dev/null || true

    # Ownership fixes — keep shallow where possible for speed.
    chown -R "$HOST_UID:$HOST_GID" "$HOST_HOME" 2>/dev/null || chown "$HOST_UID:$HOST_GID" "$HOST_HOME" 2>/dev/null || true
    # .cache/.local 可能為 symlink 到 volume，補一次明確 chown
    chown "$HOST_UID:$HOST_GID" "$HOST_HOME/.cache" "$HOST_HOME/.local" "$HOST_HOME/.config" 2>/dev/null || true

    for ws_base in /workspaces /workspace; do
        if [ -d "$ws_base" ]; then
            chown "$HOST_UID:$HOST_GID" "$ws_base" 2>/dev/null || true
            # Recursive chown for workspace contents so files created previously as root become owned by host user.
            # Limit to one level deep for performance, but ensure top-level workspace dir contents are fixed.
            # Use find to handle many files without argument overflow.
            find "$ws_base" -maxdepth 2 -exec chown "$HOST_UID:$HOST_GID" {} + 2>/dev/null || true
            # Also configure git safe.directory for the new owner.
        fi
    done

    # Comprehensive permission fix for all /opt. Use stat (not test -w as root) to avoid false negatives.
    # Optimized: only chmod paths that actually need fixing, not all-or-nothing (avoids heavy `chmod -R` on every restart when only /opt/herdr is 770).
    _has_other_w() { _p=$(stat -c %a "$1" 2>/dev/null || echo 000); _o=$(printf "%s" "$_p" | tail -c1); case "$_o" in 2|3|6|7) return 0 ;; *) return 1 ;; esac; }
    _has_other_rx() { _p=$(stat -c %a "$1" 2>/dev/null || echo 000); _o=$(printf "%s" "$_p" | tail -c1); case "$_o" in 4|5|6|7) return 0 ;; *) return 1 ;; esac; }
    for p in /opt/nvim-state/nvim/shada/main.shada /opt/nvim-state/nvim/luasnip.log \
             /opt/nvim-state/nvim/lsp.log /opt/nvim/nvim-pack-lock.json /opt/nvim-data/nvim/neo-tree.nvim.log \
             /opt/opencode/opencode.json /opt/codegpt/codegpt.yaml; do
        if [ -e "$p" ] && ! _has_other_rx "$p" 2>/dev/null; then chmod a+rX "$p" 2>/dev/null || true; fi
        if [ -e "$p" ] && ! _has_other_w "$p" 2>/dev/null; then case "$p" in /opt/codegpt/*) ;; *) chmod 0644 "$p" 2>/dev/null || chmod 0666 "$p" 2>/dev/null || true ;; esac; fi
    done
    # nvim 的 swap/backup/undo/view 是目錄，需 0777 而非 0644，否則 E303: Unable to open swap file
    for p in /opt/nvim-state/nvim/swap /opt/nvim-state/nvim/backup /opt/nvim-state/nvim/undo /opt/nvim-state/nvim/view; do
        if [ -e "$p" ] && ! _has_other_w "$p" 2>/dev/null; then
            if [ -d "$p" ]; then chmod 0777 "$p" 2>/dev/null || true; else chmod 0644 "$p" 2>/dev/null || true; fi
        fi
        if [ -e "$p" ] && [ -d "$p" ] && ! _has_other_rx "$p" 2>/dev/null; then chmod 0777 "$p" 2>/dev/null || true; fi
    done
    # 修復建置階段以 root 0700 產生的 /opt/nvim-state/nvim（image copy-up 到 volume）：
    # 父目錄 /opt/nvim-state 本身是 0777，但子目錄 nvim 可能是 0700，舊邏輯只檢查父目錄會漏掉。
    # 此處在仍為 root 時直接檢查子目錄權限並遞迴修復。
    if [ -d /opt/nvim-state/nvim ] && ! _has_other_w /opt/nvim-state/nvim 2>/dev/null; then
        chmod -R 0777 /opt/nvim-state 2>/dev/null || true
    fi
    if [ -d /opt/nvim-state/nvim/shada ] && ! _has_other_w /opt/nvim-state/nvim/shada 2>/dev/null; then
        chmod 0777 /opt/nvim-state/nvim/shada 2>/dev/null || true
        chmod 0644 /opt/nvim-state/nvim/shada/main.shada 2>/dev/null || chmod 0666 /opt/nvim-state/nvim/shada/main.shada 2>/dev/null || true
    fi
    # opencode 會在 /opt/nvim-data/opencode/log 寫檔，需一併盤點，否則切到一般 user 後會 EACCES
    for opt_path in /opt/nvim-state /opt/herdr /opt/codex /opt/nvim /opt/nvim-data /opt/nvim-data/nvim /opt/nvim-data/opencode /opt/nvim-data/opencode/log /opt/nvim-cache /opt/opencode /opt/nvim-data/rtk /opt/venv; do
        if [ -d "$opt_path" ] && ! _has_other_w "$opt_path" 2>/dev/null; then
            # For /opt/herdr fallback to simple chmod if already host-owned with 770 (host-user mode intentionally uses 770)
            if [ "$opt_path" = "/opt/herdr" ] && [ "$(stat -c %u "$opt_path" 2>/dev/null || echo 0)" = "${HOST_UID:-}" ] && [ "$(stat -c %a "$opt_path" 2>/dev/null || echo 000)" = "770" ]; then
                continue
            fi
            chmod 0777 "$opt_path" 2>/dev/null || true
            # Only recurse for small dirs; heavy nvim dirs only if truly needed and not already 777
            case "$opt_path" in
                /opt/nvim-data/nvim) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim-data/opencode) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim-data/opencode/log) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim-data) chmod 0777 "$opt_path" 2>/dev/null || true; chmod 0777 /opt/nvim-data/opencode 2>/dev/null || true; chmod 0777 /opt/nvim-data/rtk 2>/dev/null || true ;;
                /opt/nvim-state) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim-cache) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/herdr) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/codex) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/opencode) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/venv) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
            esac
        fi
    done
    # 兜底：opencode/rtk 首次以 root 啟動產生的 log 檔若已存在為 root:root 755/644，一般 user 無法寫入，補一次遞迴修復（chown 比 chmod 更徹底）
    for _fix_path in /opt/nvim-data/opencode /opt/nvim-data/rtk; do
        if [ -d "$_fix_path" ]; then
            if ! _has_other_w "$_fix_path" 2>/dev/null; then
                chown -R "$HOST_UID:$HOST_GID" "$_fix_path" 2>/dev/null || chmod -R 0777 "$_fix_path" 2>/dev/null || true
            elif [ -f "$_fix_path/log/opencode.log" ] && ! _has_other_w "$_fix_path/log/opencode.log" 2>/dev/null; then
                chown -R "$HOST_UID:$HOST_GID" "$_fix_path" 2>/dev/null || chmod -R 0777 "$_fix_path" 2>/dev/null || true
            fi
        fi
    done
    unset _fix_path
    # /opt 需檢查寫權限（git-igitt 要在 /opt/git-graph 下建檔），而 /opt/codegpt 僅需讀執行
    if [ -d /opt ] && ! _has_other_w /opt 2>/dev/null; then chmod 0777 /opt 2>/dev/null || true; fi
    # git-igitt/git-graph 共用 XDG_CONFIG_HOME=/opt，需確保子目錄可寫
    if [ -d /opt/git-graph ] || mkdir -p /opt/git-graph 2>/dev/null; then
        if [ -d /opt/git-graph ] && ! _has_other_w /opt/git-graph 2>/dev/null; then chmod 0777 /opt/git-graph 2>/dev/null || true; fi
    fi
    for opt_path in /opt/codegpt; do
        if [ -d "$opt_path" ] && ! _has_other_rx "$opt_path" 2>/dev/null; then
            chmod 0755 "$opt_path" 2>/dev/null || true
            case "$opt_path" in /opt/codegpt) chmod -R a+rX "$opt_path" 2>/dev/null || true; chmod 0644 "$opt_path/codegpt.yaml" 2>/dev/null || true ;; esac
        fi
    done
    unset -f _has_other_w _has_other_rx

    export HOME="$HOST_HOME"
    export USER="$HOST_USER"
    export LOGNAME="$HOST_USER"

    # 統一 XDG 路徑：nvim/herdr 等在 host-user 下必須指向可寫的 /opt 或 $HOME，避免預設 $HOME/.cache 權限問題
    export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
    export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
    export XDG_DATA_HOME="${XDG_DATA_HOME:-/opt/nvim-data}"
    export XDG_STATE_HOME="${XDG_STATE_HOME:-/opt/nvim-state}"
    # 確保 XDG_CACHE_HOME 存在且可寫（nvim loader 會在此建 nvim/ 子目錄）
    mkdir -p "$XDG_CACHE_HOME" 2>/dev/null || true
    chown "$HOST_UID:$HOST_GID" "$XDG_CACHE_HOME" 2>/dev/null || true
    chmod 0777 "$XDG_CACHE_HOME" 2>/dev/null || true

    # Ensure PATH includes HOME-based bins (mirrors Dockerfile logic for /root).
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) export PATH="$HOME/.local/bin:$PATH" ;;
    esac
    if [ -d "$HOME/.opencode/bin" ]; then
        case ":$PATH:" in
            *":$HOME/.opencode/bin:"*) ;;
            *) export PATH="$HOME/.opencode/bin:$PATH" ;;
        esac
    fi
    if [ -d /usr/local/go/bin ]; then
        case ":$PATH:" in
            *":/usr/local/go/bin:"*) ;;
            *) export PATH="/usr/local/go/bin:$PATH" ;;
        esac
    fi
}

setup_host_user() {
    if ! _is_host_user_enabled; then
        return 0
    fi
    prepare_host_user "$@"

    # If prepare_host_user set HOME/USER, we are still root — now drop privileges.
    if [ "$(id -u)" = "0" ] && [ -n "${HOST_USER:-}" ] && id "$HOST_USER" >/dev/null 2>&1; then
        if [ "${CODING_AGENT_KEEP_ROOT:-}" = "true" ]; then
            return 0
        fi
        if command -v gosu >/dev/null 2>&1; then
            exec gosu "$HOST_USER" "$0" "$@"
        else
            echo "coding-agent: gosu not found, cannot drop to host user" >&2
            return 0
        fi
    fi
}

common_init() {
    # Preserve entrypoint arguments for potential re-exec.
    # setup_host_user will exec gosu if mapping is requested, never returning.
    setup_host_user "$@"

    export TERM="${TERM:-xterm-256color}"
    export WORKSPACE_FOLDER="${WORKSPACE_FOLDER:-/workspace}"

    # Use $HOME (which may have been rewritten by setup_host_user) instead of hardcoded /root.
    _home="${HOME:-/root}"

    mkdir -p "$_home/.agents/skills" "$_home/.config/openspec"
    mkdir -p "$_home/.claude_setting/claude"
    ln -sfn "$_home/.claude_setting/claude" "$_home/.claude" 2>/dev/null || ln -sfn /root/.claude_setting/claude "$_home/.claude" 2>/dev/null || true
    if [ -f "$_home/.claude_setting/.claude.json" ] || [ -f /root/.claude_setting/.claude.json ]; then
        # Prefer HOME's file, fall back to /root's if HOME is newly created.
        if [ -f "$_home/.claude_setting/.claude.json" ]; then
            ln -sfn "$_home/.claude_setting/.claude.json" "$_home/.claude.json" 2>/dev/null || true
        elif [ -f /root/.claude_setting/.claude.json ]; then
            ln -sfn /root/.claude_setting/.claude.json "$_home/.claude.json" 2>/dev/null || true
        fi
    else
        ln -sfn "$_home/.claude_setting/.claude.json" "$_home/.claude.json" 2>/dev/null || true
    fi
    ln -sfn "$_home/.agents/skills" "$_home/.claude/skills" 2>/dev/null || true

    # Compatibility: if volumes were mounted at /root but HOME is now different (migration case),
    # symlink them so tools still find data.
    if [ "$_home" != "/root" ]; then
        for legacy in .local .claude_setting .codex .agents .config/opencode go; do
            if [ -e "/root/$legacy" ] && [ ! -e "$_home/$legacy" ]; then
                ln -sfn "/root/$legacy" "$_home/$legacy" 2>/dev/null || true
            fi
        done
        # .ssh is a bind mount; ensure both locations work.
        if [ -d /root/.ssh ] && [ ! -e "$_home/.ssh" ]; then
            ln -sfn /root/.ssh "$_home/.ssh" 2>/dev/null || true
        elif [ -d "$_home/.ssh" ] && [ ! -e /root/.ssh ]; then
            ln -sfn "$_home/.ssh" /root/.ssh 2>/dev/null || true
        fi
    fi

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

    # 當 CODING_AGENT_ZOMBIE_FIX=1 時，採用 daemon 化避免 herdr 直接持有 zombie（需搭配 docker --init 的 tini 回收）
    # 前景 subshell 執行 setsid 後立即退出，由 entrypoint shell 同步回收中間進程，使 supervisor sh 的 PPID 為 1
    if [ "${CODING_AGENT_ZOMBIE_FIX:-}" = "1" ]; then
        if _is_host_user_enabled 2>/dev/null && [ -n "${HOST_USER:-}" ] && id "$HOST_USER" >/dev/null 2>&1 && command -v gosu >/dev/null 2>&1; then
            ( setsid sh -c '
                PAGER=cat gosu "'"$HOST_USER"'" rtk telemetry disable >/dev/null 2>&1 || true
                PAGER=cat gosu "'"$HOST_USER"'" rtk init -g --codex >/dev/null 2>&1 || true
                PAGER=cat gosu "'"$HOST_USER"'" rtk init -g --copilot >/dev/null 2>&1 || true
                PAGER=cat gosu "'"$HOST_USER"'" rtk init -g --opencode --auto-patch >/dev/null 2>&1 || true
                PAGER=cat gosu "'"$HOST_USER"'" rtk init -g --auto-patch >/dev/null 2>&1 || true
                chmod -R 0777 /opt/nvim-data/opencode >/dev/null 2>&1 || true
                chmod -R 0777 /opt/nvim-data/rtk >/dev/null 2>&1 || true
            ' < /dev/null > /dev/null 2>&1 & )
        else
            ( setsid sh -c '
                PAGER=cat rtk telemetry disable >/dev/null 2>&1 || true
                PAGER=cat rtk init -g --codex >/dev/null 2>&1 || true
                PAGER=cat rtk init -g --copilot >/dev/null 2>&1 || true
                PAGER=cat rtk init -g --opencode --auto-patch >/dev/null 2>&1 || true
                PAGER=cat rtk init -g --auto-patch >/dev/null 2>&1 || true
            ' < /dev/null > /dev/null 2>&1 & )
        fi
        return 0
    fi

    # 原有背景化邏輯（保留給未啟用修復的 nvim/remote 等路徑）
    # Run in background to avoid blocking herdr startup (rtk can take seconds on first run)
    # 若為 host-user 模式，必須以一般 user 執行，否則會在 /opt/nvim-data/opencode 等產生 root:root 755，導致後續 opencode 以 coding-agent 寫入時 EACCES。
    if _is_host_user_enabled 2>/dev/null && [ -n "${HOST_USER:-}" ] && id "$HOST_USER" >/dev/null 2>&1 && command -v gosu >/dev/null 2>&1; then
        (
            PAGER=cat gosu "$HOST_USER" rtk telemetry disable >/dev/null 2>&1 || true
            PAGER=cat gosu "$HOST_USER" rtk init -g --codex >/dev/null 2>&1 || true
            PAGER=cat gosu "$HOST_USER" rtk init -g --copilot >/dev/null 2>&1 || true
            PAGER=cat gosu "$HOST_USER" rtk init -g --opencode --auto-patch >/dev/null 2>&1 || true
            PAGER=cat gosu "$HOST_USER" rtk init -g --auto-patch >/dev/null 2>&1 || true
            # 兜底修復：若歷史上已產生 root 權限的 opencode 快取，補 chmod
            chmod -R 0777 /opt/nvim-data/opencode 2>/dev/null || true
            chmod -R 0777 /opt/nvim-data/rtk 2>/dev/null || true
        ) >/dev/null 2>&1 &
    else
        (
            PAGER=cat rtk telemetry disable >/dev/null 2>&1 || true
            PAGER=cat rtk init -g --codex >/dev/null 2>&1 || true
            PAGER=cat rtk init -g --copilot >/dev/null 2>&1 || true
            PAGER=cat rtk init -g --opencode --auto-patch >/dev/null 2>&1 || true
            PAGER=cat rtk init -g --auto-patch >/dev/null 2>&1 || true
        ) >/dev/null 2>&1 &
    fi
    disown 2>/dev/null || true
}

patch_herdr_wrapper() {
    # A volume-mounted wrapper at $HOME/.local/bin/herdr (created by `rtk init`)
    # may unconditionally overwrite XDG_CONFIG_HOME/HERDR_CONFIG_PATH, breaking
    # the /opt/herdr socket contract. Patch it to be conditional if needed.
    _home="${HOME:-/root}"
    for base in "$_home" /root; do
        wrapper="$base/.local/bin/herdr"
        if [ -f "$wrapper" ]; then
            if grep -q 'export XDG_CONFIG_HOME="$HOME/.config"' "$wrapper" 2>/dev/null; then
                cat > "$wrapper" <<'WRAPPER_EOF'
#!/bin/sh
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export HERDR_CONFIG_PATH="${HERDR_CONFIG_PATH:-$HOME/.config/herdr/config.toml}"
if [ -n "${HERDR_SOCKET_PATH:-}" ]; then
    export HERDR_SOCKET_PATH="${HERDR_SOCKET_PATH:-$HOME/.config/herdr/herdr.sock}"
fi
exec /usr/local/bin/herdr "$@"
WRAPPER_EOF
                chmod 0755 "$wrapper" 2>/dev/null || true
            fi
        fi
    done
}
