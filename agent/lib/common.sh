#!/bin/sh

# Shared runtime initialization for all agent entrypoints.
# Keep entrypoint scripts limited to the behavior unique to each entrypoint.

_is_host_user_enabled() {
    case "${CODING_AGENT_AS_HOST_USER:-}" in
        true|1|yes|TRUE|YES|True|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

prepare_herdr_core_state() {
    _hc_owner="${1:-}"
    _hc_state_base="${XDG_STATE_HOME:-/opt/nvim-state}"
    _hc_strict="${CODING_AGENT_HC_STATE_STRICT:-false}"

    if ! python3 - "$_hc_state_base" "$_hc_owner" <<'PY'
import os
import stat
import sys

base_dir = sys.argv[1]
owner = sys.argv[2]

uid = -1
gid = -1
if owner and os.geteuid() == 0:
    parts = owner.split(":", 1)
    uid = int(parts[0])
    gid = int(parts[1]) if len(parts) > 1 and parts[1] else uid

# Open base_dir safely (reject symlink on base_dir)
os.makedirs(base_dir, exist_ok=True)
dir_flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_DIRECTORY", 0)
base_fd = os.open(base_dir, dir_flags)
try:
    bst = os.fstat(base_fd)
    if not stat.S_ISDIR(bst.st_mode):
        raise OSError(f"{base_dir} is not a directory")

    try:
        os.mkdir("herdr-core", 0o700, dir_fd=base_fd)
    except FileExistsError:
        pass

    hc_fd = os.open("herdr-core", dir_flags, dir_fd=base_fd)
finally:
    os.close(base_fd)

# Two-phase transactional repair using O(depth) open FDs:
# - Phase 1 locks all directories top-down to root:root 0700 and validates every
#   file/entry (O_NOFOLLOW, st_nlink == 1), closing each child FD immediately.
# - Phase 2 applies ownership/modes bottom-up (fchown BEFORE fchmod), recording
#   relative-path undo entries so any error rolls back in LIFO order (fchown
#   BEFORE fchmod to preserve setuid/setgid/mode bits).
dir_records = []     # (rel_tuple, is_top_or_session, dev, ino, orig_uid, orig_gid, orig_mode)
dir_id_map = {}      # rel_tuple -> (dev, ino)
file_undo = []       # (rel_tuple, kind, dev, ino, orig_uid, orig_gid, orig_mode)
locked_dir_undo = [] # (rel_tuple, dev, ino, orig_uid, orig_gid, orig_mode)

def open_rel_dir(rel_tuple, verify_ids: bool = False):
    cur = os.dup(hc_fd)
    try:
        if verify_ids and () in dir_id_map:
            cst = os.fstat(cur)
            if (cst.st_dev, cst.st_ino) != dir_id_map[()]:
                raise OSError("top-level herdr-core directory identity changed")
        prefix = ()
        for comp in rel_tuple:
            nxt = os.open(comp, dir_flags, dir_fd=cur)
            os.close(cur)
            cur = nxt
            prefix = prefix + (comp,)
            if verify_ids and prefix in dir_id_map:
                cst = os.fstat(cur)
                if (cst.st_dev, cst.st_ino) != dir_id_map[prefix]:
                    raise OSError(f"directory identity changed at {'/'.join(prefix)}")
        return cur
    except Exception:
        os.close(cur)
        raise

def restore_rel_dir(rel_tuple, expected_dev: int, expected_ino: int, u: int, g: int, m: int) -> None:
    dfd = open_rel_dir(rel_tuple, verify_ids=True)
    try:
        st = os.fstat(dfd)
        if not stat.S_ISDIR(st.st_mode) or (st.st_dev, st.st_ino) != (expected_dev, expected_ino):
            sys.stderr.write(f"coding-agent: warning: rollback skipped for replaced directory: {'/'.join(rel_tuple) or 'herdr-core'}\n")
            return
        if os.geteuid() == 0:
            os.fchown(dfd, u, g)
        os.fchmod(dfd, m)
    finally:
        os.close(dfd)

def restore_rel_entry(rel_tuple, kind: str, expected_dev: int, expected_ino: int, u: int, g: int, m: int) -> None:
    parent_fd = open_rel_dir(rel_tuple[:-1], verify_ids=True)
    name = rel_tuple[-1]
    label = "/".join(rel_tuple)
    try:
        if kind == "reg":
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent_fd)
            try:
                ist = os.fstat(fd)
                if not stat.S_ISREG(ist.st_mode) or (ist.st_dev, ist.st_ino) != (expected_dev, expected_ino) or ist.st_nlink > 1:
                    sys.stderr.write(f"coding-agent: warning: rollback skipped for replaced or hardlinked file: {label}\n")
                    return
                if os.geteuid() == 0:
                    os.fchown(fd, u, g)
                os.fchmod(fd, m)
            finally:
                os.close(fd)
        else:
            lst = os.lstat(name, dir_fd=parent_fd)
            if stat.S_ISLNK(lst.st_mode) or (lst.st_dev, lst.st_ino) != (expected_dev, expected_ino) or lst.st_nlink > 1:
                sys.stderr.write(f"coding-agent: warning: rollback skipped for replaced or hardlinked entry: {label}\n")
                return
            if os.geteuid() == 0:
                os.chown(name, u, g, dir_fd=parent_fd, follow_symlinks=False)
    finally:
        os.close(parent_fd)

def phase1_lock_and_validate(dir_fd: int, rel_tuple, is_top_or_session: bool, depth: int) -> None:
    st = os.fstat(dir_fd)
    if not stat.S_ISDIR(st.st_mode):
        raise OSError("unexpected non-directory fd")

    dev, ino = st.st_dev, st.st_ino
    orig_uid, orig_gid, orig_mode = st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode)
    dir_id_map[rel_tuple] = (dev, ino)
    # Register rollback BEFORE mutating dir_fd so even partial fchown/fchmod rolls back.
    locked_dir_undo.append((rel_tuple, dev, ino, orig_uid, orig_gid, orig_mode))
    if uid >= 0:
        os.fchown(dir_fd, 0, 0)
        os.fchmod(dir_fd, 0o700)
    dir_records.append((rel_tuple, is_top_or_session, dev, ino, orig_uid, orig_gid, orig_mode))

    for name in os.listdir(dir_fd):
        lst = os.lstat(name, dir_fd=dir_fd)
        if stat.S_ISLNK(lst.st_mode):
            # Never follow or chown symlinks (avoids touching hardlinked symlink inodes).
            continue
        if stat.S_ISDIR(lst.st_mode):
            sub_fd = os.open(name, dir_flags, dir_fd=dir_fd)
            try:
                phase1_lock_and_validate(sub_fd, rel_tuple + (name,), is_top_or_session=(depth == 0), depth=depth + 1)
            finally:
                os.close(sub_fd)
        elif stat.S_ISREG(lst.st_mode):
            item_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
            try:
                ist = os.fstat(item_fd)
                if not stat.S_ISREG(ist.st_mode):
                    raise OSError(f"entry '{name}' changed type during traversal")
                if ist.st_nlink > 1:
                    raise OSError(f"refusing to chown hardlinked file '{name}' (st_nlink={ist.st_nlink})")
            finally:
                os.close(item_fd)
        else:
            if lst.st_nlink > 1:
                raise OSError(f"refusing to chown hardlinked entry '{name}' (st_nlink={lst.st_nlink})")

def phase2_apply() -> None:
    # Apply child ownership while every directory is still locked root:root 0700 (O(depth) FDs).
    if uid >= 0:
        for rel_tuple, _is_ts, _d, _i, _ou, _og, _om in dir_records:
            dfd = open_rel_dir(rel_tuple, verify_ids=True)
            try:
                for name in os.listdir(dfd):
                    lst = os.lstat(name, dir_fd=dfd)
                    if stat.S_ISLNK(lst.st_mode) or stat.S_ISDIR(lst.st_mode):
                        continue
                    if stat.S_ISREG(lst.st_mode):
                        item_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dfd)
                        try:
                            ist = os.fstat(item_fd)
                            if not stat.S_ISREG(ist.st_mode) or ist.st_nlink > 1:
                                raise OSError(f"unsafe regular file '{name}' during apply")
                            if ist.st_uid != uid or ist.st_gid != gid:
                                orig_m = stat.S_IMODE(ist.st_mode)
                                file_undo.append((rel_tuple + (name,), "reg", ist.st_dev, ist.st_ino, ist.st_uid, ist.st_gid, orig_m))
                                os.fchown(item_fd, uid, gid)
                                os.fchmod(item_fd, orig_m)
                        finally:
                            os.close(item_fd)
                    else:
                        if lst.st_nlink > 1:
                            raise OSError(f"unsafe entry '{name}' during apply")
                        if lst.st_uid != uid or lst.st_gid != gid:
                            file_undo.append((rel_tuple + (name,), "other", lst.st_dev, lst.st_ino, lst.st_uid, lst.st_gid, stat.S_IMODE(lst.st_mode)))
                            os.chown(name, uid, gid, dir_fd=dfd, follow_symlinks=False)
            finally:
                os.close(dfd)

    # Set final ownership & mode on directories bottom-up: fchown BEFORE fchmod so
    # mode bits (including setgid if preserved on non-session subdirs) are never cleared.
    for rel_tuple, is_top_or_session, _d, _i, _ou, _og, orig_mode in reversed(dir_records):
        target_mode = 0o700 if is_top_or_session else orig_mode
        dfd = open_rel_dir(rel_tuple, verify_ids=True)
        try:
            if uid >= 0:
                os.fchown(dfd, uid, gid)
            os.fchmod(dfd, target_mode)
        finally:
            os.close(dfd)

try:
    phase1_lock_and_validate(hc_fd, (), is_top_or_session=True, depth=0)
    phase2_apply()
except Exception:
    # Re-lock any already-handed-back directories (verified by dev/ino) before rolling back
    # modified entries (each verified by dev/ino + st_nlink == 1), then restore directories.
    relocked_dirs = set()
    if uid >= 0 and file_undo:
        for rel_tuple, _is_ts, d, i, _ou, _og, _om in dir_records:
            try:
                dfd = open_rel_dir(rel_tuple, verify_ids=True)
                try:
                    st = os.fstat(dfd)
                    if stat.S_ISDIR(st.st_mode) and (st.st_dev, st.st_ino) == (d, i):
                        os.fchown(dfd, 0, 0)
                        os.fchmod(dfd, 0o700)
                        relocked_dirs.add(rel_tuple)
                finally:
                    os.close(dfd)
            except OSError as exc:
                sys.stderr.write(f"coding-agent: warning: rollback could not re-lock {'/'.join(rel_tuple) or 'herdr-core'}: {exc}\n")

    for rel_tuple, kind, d, i, u, g, m in reversed(file_undo):
        if kind != "reg" and rel_tuple[:-1] not in relocked_dirs:
            sys.stderr.write(f"coding-agent: warning: rollback skipped for non-regular entry in unlocked directory: {'/'.join(rel_tuple)}\n")
            continue
        try:
            restore_rel_entry(rel_tuple, kind, d, i, u, g, m)
        except OSError as exc:
            sys.stderr.write(f"coding-agent: warning: rollback failed for entry {'/'.join(rel_tuple)}: {exc}\n")
    for rel_tuple, d, i, u, g, m in reversed(locked_dir_undo):
        try:
            restore_rel_dir(rel_tuple, d, i, u, g, m)
        except OSError as exc:
            sys.stderr.write(f"coding-agent: warning: rollback failed for directory {'/'.join(rel_tuple) or 'herdr-core'}: {exc}\n")
    raise
finally:
    os.close(hc_fd)
PY
    then
        if [ "$_hc_strict" = "true" ]; then
            echo "coding-agent: failed to safely prepare herdr-core state directory under ${_hc_state_base}" >&2
            unset _hc_owner _hc_state_base _hc_strict
            return 1
        fi
        echo "coding-agent: warning: failed to safely prepare herdr-core state directory under ${_hc_state_base} (continuing in degraded mode)" >&2
        unset _hc_owner _hc_state_base _hc_strict
        return 0
    fi

    unset _hc_owner _hc_state_base _hc_strict
    return 0
}

prepare_host_user() {
    # Create/modify host user and fix permissions before dropping privileges via gosu.
    if ! _is_host_user_enabled; then
        return 0
    fi

    # Already non-root — nothing to do.
    if [ "$(id -u)" != "0" ]; then
        return 0
    fi

    # Strictly validate HOST_UID and HOST_GID: non-empty positive integers, non-zero.
    case "${HOST_UID:-}" in
        ''|0*|*[!0-9]*)
            echo "coding-agent: invalid or empty HOST_UID='${HOST_UID:-}' (must be a positive non-zero integer when CODING_AGENT_AS_HOST_USER is enabled)" >&2
            return 1
            ;;
    esac
    case "${HOST_GID:-}" in
        ''|0*|*[!0-9]*)
            echo "coding-agent: invalid or empty HOST_GID='${HOST_GID:-}' (must be a positive non-zero integer when CODING_AGENT_AS_HOST_USER is enabled)" >&2
            return 1
            ;;
    esac

    HOST_USER=${HOST_USER:-coding-agent}
    HOST_HOME=${HOST_HOME:-/home/$HOST_USER}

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
        return 1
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
    if [ -d "$HOST_HOME/.oh-my-zsh" ]; then
        mkdir -p "$HOST_HOME/.oh-my-zsh/cache/completions" 2>/dev/null || true
        chmod 0755 "$HOST_HOME/.oh-my-zsh/cache" "$HOST_HOME/.oh-my-zsh/cache/completions" 2>/dev/null || true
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
    mkdir -p /opt/nvim-data /opt/nvim-state /opt/opencode /opt/codex /opt/git-graph /opt/gh /opt/glab /opt/glab-cli /opt/venv 2>/dev/null || true
    chmod 0777 /opt/nvim-data /opt/nvim-state /opt/nvim-cache /opt/git-graph /opt/gh /opt/glab-cli 2>/dev/null || true
    # /opt/venv 為共用 venv，需確保一般 user 可讀寫（pip install），避免重蹈 nvim-data 權限問題
    if [ -d /opt/venv ]; then chmod 0777 /opt/venv 2>/dev/null || true; fi
    # /opt 本身需 0777，否則 host-user 無法在 XDG_CONFIG_HOME=/opt 下新建 git-graph 等子目錄（git-igitt 會 Permission denied）
    chmod 0777 /opt 2>/dev/null || true

    # Ownership fixes — keep shallow where possible for speed.
    chown -R "$HOST_UID:$HOST_GID" "$HOST_HOME" 2>/dev/null || chown "$HOST_UID:$HOST_GID" "$HOST_HOME" 2>/dev/null || true
    # .cache/.local 可能為 symlink 到 volume，補一次明確 chown
    chown "$HOST_UID:$HOST_GID" "$HOST_HOME/.cache" "$HOST_HOME/.local" "$HOST_HOME/.config" 2>/dev/null || true

    for ws_base in /workspaces; do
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
    # Optimized: only chmod paths that actually need fixing, not all-or-nothing.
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
    # 修復建置階段以 root 0700 產生的 /opt/nvim-state/nvim 與 /opt/nvim-state/opencode（image copy-up 到 volume）：
    # 嚴格限縮於 nvim 與 opencode 子目錄，絕不遞迴觸碰 /opt/nvim-state/herdr-core（須維持 0700）。
    for _state_sub in /opt/nvim-state/nvim /opt/nvim-state/opencode; do
        if [ -d "$_state_sub" ] && ! _has_other_w "$_state_sub" 2>/dev/null; then
            chmod -R 0777 "$_state_sub" 2>/dev/null || true
        fi
    done
    unset _state_sub
    if [ -d /opt/nvim-state/nvim/shada ] && ! _has_other_w /opt/nvim-state/nvim/shada 2>/dev/null; then
        chmod 0777 /opt/nvim-state/nvim/shada 2>/dev/null || true
        chmod 0644 /opt/nvim-state/nvim/shada/main.shada 2>/dev/null || chmod 0666 /opt/nvim-state/nvim/shada/main.shada 2>/dev/null || true
    fi
    # opencode 會在 /opt/nvim-data/opencode/log 寫檔，需一併盤點，否則切到一般 user 後會 EACCES
    for opt_path in /opt/nvim-state /opt/codex /opt/nvim /opt/nvim-data /opt/nvim-data/nvim /opt/nvim-data/opencode /opt/nvim-data/opencode/log /opt/nvim-cache /opt/opencode /opt/nvim-data/rtk /opt/gh /opt/glab /opt/glab-cli /opt/venv; do
        if [ -d "$opt_path" ] && ! _has_other_w "$opt_path" 2>/dev/null; then
            chmod 0777 "$opt_path" 2>/dev/null || true
            # Only recurse for small dirs; never recurse /opt/nvim-state to protect /opt/nvim-state/herdr-core
            case "$opt_path" in
                /opt/nvim-data/nvim) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim-data/opencode) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim-data/opencode/log) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim-data) chmod 0777 "$opt_path" 2>/dev/null || true; chmod 0777 /opt/nvim-data/opencode 2>/dev/null || true; chmod 0777 /opt/nvim-data/rtk 2>/dev/null || true ;;
                /opt/nvim-state)
                    chmod 0777 "$opt_path" 2>/dev/null || true
                    for _state_sub in /opt/nvim-state/nvim /opt/nvim-state/opencode; do
                        if [ -d "$_state_sub" ]; then
                            chmod -R 0777 "$_state_sub" 2>/dev/null || true
                        fi
                    done
                    unset _state_sub
                    ;;
                /opt/nvim-cache) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/nvim) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/codex) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/opencode) chmod -R 0777 "$opt_path" 2>/dev/null || true ;;
                /opt/gh) chmod 0777 "$opt_path" 2>/dev/null || true; chmod 0755 "$opt_path/bin" 2>/dev/null || true; chmod 0755 "$opt_path/bin/gh" 2>/dev/null || true; find "$opt_path" -maxdepth 1 -type f -exec chmod 0666 {} + 2>/dev/null || true ;;
                /opt/glab) chmod -R a+rX "$opt_path" 2>/dev/null || true ;;
                /opt/glab-cli) chmod 0777 "$opt_path" 2>/dev/null || true; find "$opt_path" -type f -exec chmod 0666 {} + 2>/dev/null || true; find "$opt_path" -type d -exec chmod 0777 {} + 2>/dev/null || true ;;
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
    # /opt 需檢查寫權限（git-igitt 要在 /opt/git-graph 下建檔），而 /opt/codegpt、/opt/herdr-core、/opt/herdr-file-viewer 僅需讀執行
    if [ -d /opt ] && ! _has_other_w /opt 2>/dev/null; then chmod 0777 /opt 2>/dev/null || true; fi
    # git-igitt/git-graph 共用 XDG_CONFIG_HOME=/opt，需確保子目錄可寫
    if [ -d /opt/git-graph ] || mkdir -p /opt/git-graph 2>/dev/null; then
        if [ -d /opt/git-graph ] && ! _has_other_w /opt/git-graph 2>/dev/null; then chmod 0777 /opt/git-graph 2>/dev/null || true; fi
    fi
    for opt_path in /opt/codegpt /opt/herdr-core /opt/herdr-file-viewer /opt/gh /opt/glab; do
        if [ -d "$opt_path" ]; then
            if ! _has_other_rx "$opt_path" 2>/dev/null; then
                chmod 0755 "$opt_path" 2>/dev/null || true
            fi
            chmod -R a+rX "$opt_path" 2>/dev/null || true
            case "$opt_path" in
                /opt/codegpt) chmod 0644 "$opt_path/codegpt.yaml" 2>/dev/null || true ;;
            esac
        fi
    done
    # gh/glab-cli config dirs need writable for host-user
    for opt_path in /opt/gh /opt/glab-cli; do
        if [ -d "$opt_path" ] && ! _has_other_w "$opt_path" 2>/dev/null; then
            chmod 0777 "$opt_path" 2>/dev/null || true
        fi
    done
    unset -f _has_other_w _has_other_rx

    export HOME="$HOST_HOME"
    export USER="$HOST_USER"
    export LOGNAME="$HOST_USER"

    # 統一 XDG 路徑：nvim/herdr-core 等在 host-user 下必須指向可寫的 /opt 或 $HOME，避免預設 $HOME/.cache 權限問題
    export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
    export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
    export XDG_DATA_HOME="${XDG_DATA_HOME:-/opt/nvim-data}"
    export XDG_STATE_HOME="${XDG_STATE_HOME:-/opt/nvim-state}"
    export GH_CONFIG_DIR="${GH_CONFIG_DIR:-/opt/gh}"
    # 確保 XDG_CACHE_HOME 存在且可寫（nvim loader 會在此建 nvim/ 子目錄）
    mkdir -p "$XDG_CACHE_HOME" 2>/dev/null || true
    chown "$HOST_UID:$HOST_GID" "$XDG_CACHE_HOME" 2>/dev/null || true
    chmod 0777 "$XDG_CACHE_HOME" 2>/dev/null || true

    # Prepare herdr-core state ownership and 0700 perms as root before exec gosu.
    if [ "${CODING_AGENT_PREPARE_HC_STATE:-false}" = "true" ]; then
        prepare_herdr_core_state "${HOST_UID}:${HOST_GID}" || return 1
    fi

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
    prepare_host_user "$@" || return 1

    # If prepare_host_user succeeded and we are still root, drop privileges.
    if [ "$(id -u)" = "0" ] && [ -n "${HOST_USER:-}" ] && id "$HOST_USER" >/dev/null 2>&1; then
        if command -v gosu >/dev/null 2>&1; then
            exec gosu "$HOST_USER" "$0" "$@"
        else
            echo "coding-agent: gosu not found, cannot drop to host user" >&2
            return 1
        fi
    fi
}

common_init() {
    # Preserve entrypoint arguments for potential re-exec.
    # setup_host_user will exec gosu if mapping is requested, never returning.
    setup_host_user "$@" || return 1

    # When staying as root (non-host-user mode) or running directly as non-root
    # without host-user mapping, prepare herdr-core state here if requested.
    if [ "${CODING_AGENT_PREPARE_HC_STATE:-false}" = "true" ]; then
        if [ "$(id -u)" = "0" ]; then
            prepare_herdr_core_state "0:0" || return 1
        elif ! _is_host_user_enabled; then
            prepare_herdr_core_state "" || return 1
        fi
    fi

    export TERM="${TERM:-xterm-256color}"
    export WORKSPACE_FOLDER="${WORKSPACE_FOLDER:-/workspaces}"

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

    # Image 級 container 注意事項：/opt/coding-agent 非 volume，link/注入到各工具實際讀取位置（處理 volume 蓋掉 image 層）
    if [ ! -f /opt/coding-agent/instructions.md ] && [ -f "$_home/.config/opencode/../../../workspaces/codeing-agent-devcontainer/config/instructions/container.md" ]; then
        mkdir -p /opt/coding-agent 2>/dev/null || true
        cp "$_home/.config/opencode/../../../workspaces/codeing-agent-devcontainer/config/instructions/container.md" /opt/coding-agent/instructions.md 2>/dev/null || true
    fi
    if [ ! -f /opt/coding-agent/instructions.md ] && [ -f "/workspaces/codeing-agent-devcontainer/config/instructions/container.md" ]; then
        mkdir -p /opt/coding-agent 2>/dev/null || true
        cp "/workspaces/codeing-agent-devcontainer/config/instructions/container.md" /opt/coding-agent/instructions.md 2>/dev/null || true
    fi
    if [ -f /opt/coding-agent/instructions.md ]; then
        mkdir -p "$_home/.config/opencode" "$_home/.codex" "$_home/.claude_setting/claude" /opt/opencode 2>/dev/null || true
        # opencode 全域（log: watcher /root/.config/opencode/AGENTS.md + /opt/opencode/AGENTS.md）- 原本為空，直接 link
        [ ! -e "$_home/.config/opencode/AGENTS.md" ] && ln -sfn /opt/coding-agent/instructions.md "$_home/.config/opencode/AGENTS.md" 2>/dev/null || true
        [ ! -e /opt/opencode/AGENTS.md ] && ln -sfn /opt/coding-agent/instructions.md /opt/opencode/AGENTS.md 2>/dev/null || true
        # codex/claude 全域已有內容（RTK + CodeGraph），用 @ 引用追加而非覆蓋
        if [ -f "$_home/.codex/AGENTS.md" ] && ! grep -q "coding-agent/instructions" "$_home/.codex/AGENTS.md" 2>/dev/null; then
            printf '\n@%s\n' "/opt/coding-agent/instructions.md" >> "$_home/.codex/AGENTS.md" 2>/dev/null || true
        elif [ ! -e "$_home/.codex/AGENTS.md" ]; then
            ln -sfn /opt/coding-agent/instructions.md "$_home/.codex/AGENTS.md" 2>/dev/null || true
        fi
        if [ -f "$_home/.claude_setting/claude/CLAUDE.md" ] && ! grep -q "coding-agent/instructions" "$_home/.claude_setting/claude/CLAUDE.md" 2>/dev/null; then
            printf '\n@%s\n' "/opt/coding-agent/instructions.md" >> "$_home/.claude_setting/claude/CLAUDE.md" 2>/dev/null || true
        elif [ ! -e "$_home/.claude_setting/claude/CLAUDE.md" ]; then
            ln -sfn /opt/coding-agent/instructions.md "$_home/.claude_setting/claude/CLAUDE.md" 2>/dev/null || true
        fi
    fi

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
    if [ -n "${GIT_TOKEN:-}" ] || [ -n "${GH_TOKEN:-}" ] || [ -n "${GITLAB_TOKEN:-}" ] || [ -n "${GLAB_TOKEN:-}" ]; then
        export GIT_ASKPASS=/usr/local/bin/git-askpass
        export GIT_TERMINAL_PROMPT=0
    fi
}

initialize_rtk() {
    if ! command -v rtk >/dev/null 2>&1; then
        return 0
    fi

    # 當 CODING_AGENT_ZOMBIE_FIX=1 時，採用 daemon 化避免前景主進程直接持有 zombie（需搭配 docker --init 的 tini 回收）
    # 前景 subshell 執行 setsid 後立即退出，由 entrypoint shell 同步回收中間進程，使 supervisor sh 的 PPID 為 1
    if [ "${CODING_AGENT_ZOMBIE_FIX:-}" = "1" ]; then
        if [ "$(id -u)" = "0" ] && _is_host_user_enabled 2>/dev/null && [ -n "${HOST_USER:-}" ] && id "$HOST_USER" >/dev/null 2>&1 && command -v gosu >/dev/null 2>&1; then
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
    # Run in background to avoid blocking entrypoint startup (rtk can take seconds on first run)
    if [ "$(id -u)" = "0" ] && _is_host_user_enabled 2>/dev/null && [ -n "${HOST_USER:-}" ] && id "$HOST_USER" >/dev/null 2>&1 && command -v gosu >/dev/null 2>&1; then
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
