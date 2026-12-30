#!/bin/sh

# Shared runtime initialization for all agent entrypoints.
# Keep entrypoint scripts limited to the behavior unique to each entrypoint.

_is_host_user_enabled() {
    case "${CODING_AGENT_AS_HOST_USER:-}" in
        true|1|yes|TRUE|YES|True|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

# --- Embedded Python helpers ------------------------------------------------
# Startup code touches persisted volumes and caller-controlled paths as root, so
# every filesystem mutation goes through directory FDs instead of path strings:
# O_NOFOLLOW rejects symlinks, st_nlink == 1 rejects hardlinks, and mnt_id from
# /proc/self/fdinfo rejects nested bind mounts (st_dev cannot see those).
_ca_py_prelude() {
    cat <<'PY'
import ctypes
import errno
import json
import math
import os
import re
import secrets
import signal
import stat
import subprocess
import sys
import tempfile
import time

DFLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_DIRECTORY
PFLAGS = os.O_PATH | os.O_NOFOLLOW
MAX_BYTES = 1048576
RENAME_NOREPLACE = 1
INSTRUCTIONS = "/opt/coding-agent/instructions.md"
# HOME paths that may each be an independent mount (official named volumes).
MANAGED_HOME_ROOTS = ("go", ".local", ".claude_setting", ".codex", ".agents", ".config/opencode")
XDG_OPT_NAMES = ("nvim-cache", "nvim-data", "nvim-state")
FDINFO = "/proc/self/fdinfo"
PROC_FD = "/proc/self/fd"
SYNC_BUDGET = 5.0

os.umask(0o022)


class Unsafe(OSError):
    pass


def warn(msg):
    sys.stderr.write(f"coding-agent: warning: {msg}\n")


def mnt_id(fd):
    try:
        with open(f"{FDINFO}/{fd}", encoding="ascii") as fh:
            for line in fh:
                if line.startswith("mnt_id:"):
                    return line.split(":", 1)[1].strip()
    except OSError as exc:
        raise Unsafe(f"/proc/self/fdinfo is unavailable: {exc}") from exc
    raise Unsafe("mnt_id is missing from /proc/self/fdinfo")


def open_dir(name, dir_fd=None):
    return os.open(name, DFLAGS, dir_fd=dir_fd)


def lstat_or_none(name, dir_fd):
    try:
        return os.lstat(name, dir_fd=dir_fd)
    except FileNotFoundError:
        return None


def same_inode(a, b):
    return (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)


def pin_regular(dir_fd, name, mid):
    """O_PATH-pin a single-link regular file on mount `mid`; returns (pfd, stat)."""
    pfd = os.open(name, PFLAGS, dir_fd=dir_fd)
    try:
        st = os.fstat(pfd)
        if stat.S_ISLNK(st.st_mode):
            raise Unsafe(f"{name} is a symlink")
        if not stat.S_ISREG(st.st_mode):
            raise Unsafe(f"{name} is not a regular file")
        if st.st_nlink != 1:
            raise Unsafe(f"{name} is hardlinked (st_nlink={st.st_nlink})")
        if mnt_id(pfd) != mid:
            raise Unsafe(f"{name} is a separate mount")
        return pfd, st
    except BaseException:
        os.close(pfd)
        raise


def reopen_pinned(pfd, st, mid, flags=os.O_RDONLY):
    """Reopen an O_PATH FD as a usable FD (fchown/fchmod on O_PATH give EBADF)."""
    rfd = os.open(f"{PROC_FD}/{pfd}", flags | os.O_NONBLOCK)
    try:
        rst = os.fstat(rfd)
        if not same_inode(rst, st) or rst.st_nlink != 1 or mnt_id(rfd) != mid:
            raise Unsafe("file identity changed while reopening")
        return rfd
    except BaseException:
        os.close(rfd)
        raise


def read_bounded_fd(fd, max_bytes=MAX_BYTES):
    if os.fstat(fd).st_size > max_bytes:
        raise Unsafe(f"file exceeds {max_bytes} bytes")
    chunks = []
    total = 0
    while total <= max_bytes:
        chunk = os.read(fd, min(65536, max_bytes + 1 - total))
        if not chunk:
            return b"".join(chunks)
        chunks.append(chunk)
        total += len(chunk)
    raise Unsafe(f"file exceeds {max_bytes} bytes")


def read_regular(dir_fd, name, mid):
    pfd, st = pin_regular(dir_fd, name, mid)
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
        try:
            if not same_inode(os.fstat(fd), st):
                raise Unsafe(f"{name} changed while opening")
            return read_bounded_fd(fd), st
        finally:
            os.close(fd)
    finally:
        os.close(pfd)


def write_all(fd, data):
    view = memoryview(data)
    while view:
        view = view[os.write(fd, view):]


def rename_noreplace(dir_fd, src, dst):
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renameat2(dir_fd, os.fsencode(src), dir_fd, os.fsencode(dst), RENAME_NOREPLACE) != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err), dst)


def _tmp_name(name):
    return f".{name}.ca-tmp.{os.getpid()}.{secrets.token_hex(4)}"


def _unlink_quiet(dir_fd, name):
    try:
        os.unlink(name, dir_fd=dir_fd)
    except OSError:
        pass


def publish_new_file_noreplace(dir_fd, name, data, mode, uid=-1, gid=-1):
    """Atomically publish a new file; False if `name` already exists."""
    tmp = _tmp_name(name)
    try:
        tfd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600, dir_fd=dir_fd)
        try:
            write_all(tfd, data)
            if uid >= 0:
                os.fchown(tfd, uid, gid)
            os.fchmod(tfd, mode)
            os.fsync(tfd)
        finally:
            os.close(tfd)
        try:
            rename_noreplace(dir_fd, tmp, name)
        except FileExistsError:
            return False
        tmp = None
        return True
    finally:
        if tmp is not None:
            _unlink_quiet(dir_fd, tmp)


def replace_existing_file_atomic(dir_fd, name, data, orig_uid, orig_gid, orig_mode, expect=None):
    """Replace a file keeping its POSIX (uid, gid, mode); raises and keeps the original otherwise."""
    if os.geteuid() != 0 and orig_uid != os.geteuid():
        raise Unsafe(f"{name} is owned by uid {orig_uid}")
    if len(data) > MAX_BYTES:
        # The next start could not read it back.
        raise Unsafe(f"updated {name} would exceed {MAX_BYTES} bytes")
    tmp = _tmp_name(name)
    try:
        tfd = os.open(tmp, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600, dir_fd=dir_fd)
        try:
            write_all(tfd, data)
            if os.geteuid() == 0:
                os.fchown(tfd, orig_uid, orig_gid)
            elif os.fstat(tfd).st_gid != orig_gid:
                os.fchown(tfd, -1, orig_gid)
            os.fchmod(tfd, orig_mode)
            nst = os.fstat(tfd)
            if (nst.st_uid, nst.st_gid, stat.S_IMODE(nst.st_mode)) != (orig_uid, orig_gid, orig_mode):
                raise Unsafe(f"cannot preserve owner/group/mode of {name}")
            os.fsync(tfd)
        finally:
            os.close(tfd)
        if expect is not None:
            cur = os.lstat(name, dir_fd=dir_fd)
            if not same_inode(cur, expect) or (cur.st_size, cur.st_mtime_ns) != (expect.st_size, expect.st_mtime_ns):
                raise Unsafe(f"{name} changed concurrently")
        os.replace(tmp, name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
        tmp = None
    finally:
        if tmp is not None:
            _unlink_quiet(dir_fd, tmp)


def replace_from_stat(dir_fd, name, data, st):
    replace_existing_file_atomic(dir_fd, name, data, st.st_uid, st.st_gid, stat.S_IMODE(st.st_mode), expect=st)


def ensure_dir(dir_fd, name, mid, mode=0o755, uid=-1, gid=-1, may_mount=False):
    """Open (creating if missing) a child directory; returns (fd, mnt_id).

    An existing directory may be its own mount only when `may_mount` is set."""
    created = False
    try:
        fd = open_dir(name, dir_fd)
    except FileNotFoundError:
        try:
            os.mkdir(name, 0o700, dir_fd=dir_fd)
            created = True
        except FileExistsError:
            pass
        fd = open_dir(name, dir_fd)
    try:
        got = mnt_id(fd)
        if got != mid and (created or not may_mount):
            raise Unsafe(f"{name} is an unexpected mount")
        if created:
            if uid >= 0:
                os.fchown(fd, uid, gid)
            os.fchmod(fd, mode)
        return fd, got
    except BaseException:
        os.close(fd)
        if created:
            try:
                os.rmdir(name, dir_fd=dir_fd)
            except OSError:
                pass
        raise


def split_abs(path):
    if not path.startswith("/"):
        raise Unsafe(f"{path!r} is not an absolute path")
    parts = [p for p in path.split("/") if p]
    if any(p in (".", "..") for p in parts):
        raise Unsafe(f"{path!r} is not normalized")
    return parts


def open_abs_dir(path, create_leaf=False):
    """Walk from / without following symlinks; returns (fd, mnt_id)."""
    parts = split_abs(path)
    cur = open_dir("/")
    try:
        mid = mnt_id(cur)
        for i, part in enumerate(parts):
            if create_leaf and i == len(parts) - 1:
                nxt, mid = ensure_dir(cur, part, mid, may_mount=True)
            else:
                nxt = open_dir(part, cur)
            os.close(cur)
            cur = nxt
            mid = mnt_id(cur)
        return cur, mid
    except BaseException:
        os.close(cur)
        raise


def open_home_subdir(home_fd, home_mid, rel, create=True, uid=-1, gid=-1):
    """Open a directory below HOME; only MANAGED_HOME_ROOTS may be separate mounts."""
    cur, mid = os.dup(home_fd), home_mid
    prefix = ""
    try:
        for part in rel.split("/"):
            prefix = f"{prefix}/{part}" if prefix else part
            managed = prefix in MANAGED_HOME_ROOTS
            lst = lstat_or_none(part, cur)
            if managed and lst is not None and stat.S_ISLNK(lst.st_mode) \
                    and os.readlink(part, dir_fd=cur) == f"/root/{prefix}":
                # Migration link created by an earlier image for volumes at /root.
                nxt, mid = open_abs_dir(f"/root/{prefix}")
            elif create:
                nxt, mid = ensure_dir(cur, part, mid, uid=uid, gid=gid, may_mount=managed)
            else:
                nxt = open_dir(part, cur)
                try:
                    got = mnt_id(nxt)
                    if got != mid and not managed:
                        raise Unsafe(f"{prefix} is an unexpected mount")
                except BaseException:
                    os.close(nxt)
                    raise
                mid = got
            os.close(cur)
            cur = nxt
        return cur, mid
    except BaseException:
        os.close(cur)
        raise


def open_opt():
    fd, mid = open_abs_dir("/opt")
    st = os.fstat(fd)
    if (st.st_uid, st.st_gid) != (0, 0):
        os.close(fd)
        raise Unsafe("/opt is not owned by root:root")
    return fd, mid


def open_xdg_dir(path, home, uid=-1, gid=-1):
    """Open (creating if missing) an allowlisted XDG base directory; returns (fd, mnt_id)."""
    if path in tuple(f"/opt/{n}" for n in XDG_OPT_NAMES):
        opt_fd, opt_mid = open_opt()
        try:
            return ensure_dir(opt_fd, path[len("/opt/"):], opt_mid, mode=0o777, may_mount=True)
        finally:
            os.close(opt_fd)
    home = "/" + "/".join(split_abs(home))
    if path not in (f"{home}/.cache", f"{home}/.local/share", f"{home}/.local/state"):
        raise Unsafe(f"{path} is not an allowed XDG directory")
    home_fd, home_mid = open_abs_dir(home)
    try:
        cur, mid = os.dup(home_fd), home_mid
        for i, part in enumerate(path[len(home) + 1:].split("/")):
            try:
                nxt, mid = ensure_dir(cur, part, mid, uid=uid, gid=gid, may_mount=(i == 0 and part == ".local"))
            finally:
                os.close(cur)
            cur = nxt
        return cur, mid
    finally:
        os.close(home_fd)


def git_config_edit(data, pairs, only_missing=False):
    """Apply git config settings to `data` in a private directory and return the result."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_CONFIG")}
    with tempfile.TemporaryDirectory(prefix="ca-git-", dir="/tmp") as tmp:
        env["HOME"] = tmp
        path = os.path.join(tmp, "config")
        with open(path, "wb") as fh:
            fh.write(data)
        base = ["git", "config", "--file", path]
        for key, value in pairs:
            if only_missing:
                rc = subprocess.run(base + ["--get", key], env=env, cwd=tmp, stdin=subprocess.DEVNULL,
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode
                if rc == 0:
                    continue
                if rc != 1:
                    raise Unsafe(".gitconfig is not a valid git config file")
            res = subprocess.run(base + [key, value], env=env, cwd=tmp, stdin=subprocess.DEVNULL,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
            if res.returncode != 0:
                raise Unsafe(f"git config {key} failed: {res.stderr.strip()}")
        with open(path, "rb") as fh:
            return read_bounded_fd(fh.fileno())


def own_entry(dir_fd, name, mid, uid, gid, extra_mode=0):
    pfd, st = pin_regular(dir_fd, name, mid)
    try:
        rfd = reopen_pinned(pfd, st, mid)
        try:
            os.fchown(rfd, uid, gid)
            os.fchmod(rfd, stat.S_IMODE(st.st_mode) | extra_mode)
        finally:
            os.close(rfd)
    finally:
        os.close(pfd)
PY
}

# Run the prelude plus the program on stdin. -I keeps the caller-controlled cwd
# and PYTHON* variables out of the import path while running as root.
_ca_python() {
    { _ca_py_prelude; cat; } | python3 -I - "$@"
}

prepare_herdr_core_state() {
    _hc_owner="${1:-}"
    _hc_state_base="${XDG_STATE_HOME:-/opt/nvim-state}"
    _hc_strict="${CODING_AGENT_HC_STATE_STRICT:-false}"

    if ! _ca_python "$_hc_state_base" "$_hc_owner" "${HOME:-/root}" <<'PY'
base_dir, owner, home = sys.argv[1:4]

uid = -1
gid = -1
if owner and os.geteuid() == 0:
    parts = owner.split(":", 1)
    uid = int(parts[0])
    gid = int(parts[1]) if len(parts) > 1 and parts[1] else uid

dir_flags = DFLAGS


def preflight(fd):
    """Read-only check that the whole tree lives on the herdr-core mount."""
    for name in os.listdir(fd):
        lst = os.lstat(name, dir_fd=fd)
        if stat.S_ISLNK(lst.st_mode):
            continue
        is_dir = stat.S_ISDIR(lst.st_mode)
        sub = os.open(name, dir_flags if is_dir else PFLAGS, dir_fd=fd)
        try:
            check_mount(sub, name)
            if is_dir:
                preflight(sub)
        finally:
            os.close(sub)


def check_mount(fd, name):
    if mnt_id(fd) != hc_mid:
        raise Unsafe(f"refusing nested mount '{name}'")


# herdr-core itself may be an official separate mount (tmpfs or named volume);
# nothing below it may be.
try:
    base_fd, base_mid = open_xdg_dir(base_dir, home, uid, gid)
    try:
        hc_fd, hc_mid = ensure_dir(base_fd, "herdr-core", base_mid, mode=0o700, may_mount=True)
    finally:
        os.close(base_fd)
    preflight(hc_fd)
except OSError as exc:
    sys.stderr.write(f"coding-agent: unsafe herdr-core state under {base_dir}: {exc}\n")
    sys.exit(1)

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
            check_mount(cur, "/".join(prefix))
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
                check_mount(fd, name)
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
    check_mount(dir_fd, "/".join(rel_tuple) or "herdr-core")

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
                check_mount(item_fd, name)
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
                            check_mount(item_fd, name)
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
                        pfd = os.open(name, PFLAGS, dir_fd=dfd)
                        try:
                            check_mount(pfd, name)
                        finally:
                            os.close(pfd)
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

# Reset XDG_{CACHE,DATA,STATE}_HOME to the image defaults unless they are one of
# the two supported locations, so later mkdir/chown cannot be steered elsewhere.
sanitize_xdg_env() {
    _xdg_home="${HOME:-/root}"
    export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-/opt}"
    XDG_CACHE_HOME="$(_sanitize_xdg_value XDG_CACHE_HOME "${XDG_CACHE_HOME:-}" /opt/nvim-cache "$_xdg_home/.cache" "$_xdg_home/.cache")"
    XDG_DATA_HOME="$(_sanitize_xdg_value XDG_DATA_HOME "${XDG_DATA_HOME:-}" /opt/nvim-data "$_xdg_home/.local/share" "$_xdg_home/.local")"
    XDG_STATE_HOME="$(_sanitize_xdg_value XDG_STATE_HOME "${XDG_STATE_HOME:-}" /opt/nvim-state "$_xdg_home/.local/state" "$_xdg_home/.local")"
    export XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME
    unset _xdg_home
}

_sanitize_xdg_value() {
    # $1=name $2=value $3=default $4=allowed HOME path $5=its first component
    if [ -z "$2" ] || [ "$2" = "$3" ]; then
        printf '%s' "$3"
    elif [ "$2" = "$4" ] && [ ! -L "$4" ] && [ ! -L "$5" ]; then
        printf '%s' "$2"
    else
        echo "coding-agent: warning: ignoring unsupported $1='$2'; using $3" >&2
        printf '%s' "$3"
    fi
}

# $1=path $2=optional uid:gid for newly created directories under $HOME
ensure_safe_xdg_dir() {
    _ca_python "$1" "${HOME:-/root}" "${2:-}" <<'PY' || true
path, home, owner = sys.argv[1:4]
uid, gid = (int(x) for x in owner.split(":")) if owner else (-1, -1)
try:
    fd, _ = open_xdg_dir(path, home, uid, gid)
    try:
        if path.startswith("/opt/") and os.geteuid() == 0 and stat.S_IMODE(os.fstat(fd).st_mode) & 0o777 != 0o777:
            os.fchmod(fd, 0o777)
    finally:
        os.close(fd)
except OSError as exc:
    warn(f"cannot safely prepare {path}: {exc}")
PY
}

ensure_safe_xdg_dirs() {
    for _xdg_dir in "$XDG_CACHE_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME"; do
        ensure_safe_xdg_dir "$_xdg_dir" "${1:-}"
    done
    unset _xdg_dir
}

# HOST_HOME must be exactly /home/<name> below a root-controlled /home.
validate_host_home() {
    _ca_python "$1" <<'PY'
path = sys.argv[1]
try:
    match = re.fullmatch(r"/home/([A-Za-z0-9._-]+)", path)
    if not match or match.group(1) in (".", ".."):
        raise Unsafe("must be /home/<name>")
    root_fd = open_dir("/")
    home_root_fd = open_dir("home", root_fd)
    st = os.fstat(home_root_fd)
    if (st.st_uid, st.st_gid) != (0, 0) or st.st_mode & 0o022:
        raise Unsafe("/home must be root:root and not group/other writable")
    lst = lstat_or_none(match.group(1), home_root_fd)
    if lst is not None and not stat.S_ISDIR(lst.st_mode):
        raise Unsafe("exists but is not a real directory")
except OSError as exc:
    sys.stderr.write(f"coding-agent: refusing HOST_HOME={path!r}: {exc}\n")
    sys.exit(1)
PY
}

# Make the image's writable /opt directories usable by the host user.
# /opt/codex, /opt/rtk, /opt/coding-agent and /opt/nvim-state/herdr-core are
# deliberately never touched here.
fix_opt_writable_tree_safe() {
    _ca_python "$1" "$2" <<'PY' || true
uid, gid = int(sys.argv[1]), int(sys.argv[2])


def fix_dir(fd):
    st = os.fstat(fd)
    if st.st_uid == 0 and st.st_mode & 0o007 != 0o007:
        os.fchown(fd, uid, gid)
        os.fchmod(fd, stat.S_IMODE(st.st_mode) | 0o700)


def fix_tree(fd, mid, label, recurse=True):
    # Only root-owned entries the host user cannot use are changed; rewriting
    # everything would copy up hundreds of MB from the image layer.
    for name in os.listdir(fd):
        path = f"{label}/{name}"
        try:
            lst = os.lstat(name, dir_fd=fd)
            if stat.S_ISDIR(lst.st_mode):
                if not recurse:
                    continue
                sub = open_dir(name, fd)
                try:
                    if mnt_id(sub) != mid:
                        raise Unsafe("nested mount")
                    fix_dir(sub)
                    fix_tree(sub, mid, path)
                finally:
                    os.close(sub)
            elif stat.S_ISREG(lst.st_mode) and lst.st_uid == 0 and lst.st_mode & 0o006 != 0o006:
                own_entry(fd, name, mid, uid, gid, 0o600)
        except OSError as exc:
            warn(f"skipping {path}: {exc}")


def fix_root(opt_fd, opt_mid, name, may_mount, create, subdirs=None, recurse=True):
    path = f"/opt/{name}"
    try:
        if not create and lstat_or_none(name, opt_fd) is None:
            return
        fd, mid = ensure_dir(opt_fd, name, opt_mid, mode=0o777, may_mount=may_mount)
    except OSError as exc:
        warn(f"skipping {path}: {exc}")
        return
    try:
        mode = stat.S_IMODE(os.fstat(fd).st_mode)
        was_writable = mode & 0o007 == 0o007
        if not was_writable:
            os.fchmod(fd, mode | 0o777)
        if subdirs is None:
            if name != "venv" or not was_writable:
                fix_tree(fd, mid, path, recurse)
            return
        for sub_name in subdirs:
            if lstat_or_none(sub_name, fd) is None:
                continue
            try:
                sub = open_dir(sub_name, fd)
                try:
                    if mnt_id(sub) != mid:
                        raise Unsafe("nested mount")
                    fix_dir(sub)
                    fix_tree(sub, mid, f"{path}/{sub_name}")
                finally:
                    os.close(sub)
            except OSError as exc:
                warn(f"skipping {path}/{sub_name}: {exc}")
    except OSError as exc:
        warn(f"skipping {path}: {exc}")
    finally:
        os.close(fd)


try:
    opt_fd, opt_mid = open_opt()
    if stat.S_IMODE(os.fstat(opt_fd).st_mode) != 0o1777:
        os.fchmod(opt_fd, 0o1777)
except OSError as exc:
    warn(f"skipping /opt permission repair: {exc}")
    sys.exit(0)

fix_root(opt_fd, opt_mid, "nvim-data", True, True, ("nvim", "opencode", "rtk"))
fix_root(opt_fd, opt_mid, "nvim-state", True, True, ("nvim", "opencode"))
fix_root(opt_fd, opt_mid, "nvim-cache", True, True)
fix_root(opt_fd, opt_mid, "opencode", False, True)
fix_root(opt_fd, opt_mid, "gh", False, True, recurse=False)
fix_root(opt_fd, opt_mid, "glab-cli", False, True)
fix_root(opt_fd, opt_mid, "nvim", False, False)
fix_root(opt_fd, opt_mid, "venv", False, False)
PY
}

# Hand root-owned workspace entries (two levels) to the host user.
fix_workspaces_ownership_safe() {
    _ca_python "$1" "$2" <<'PY' || true
uid, gid = int(sys.argv[1]), int(sys.argv[2])


def own_dir(fd):
    st = os.fstat(fd)
    if st.st_uid == 0:
        os.fchown(fd, uid, gid)
        os.fchmod(fd, stat.S_IMODE(st.st_mode))


def fix_workspace(fd, mid, label):
    for name in os.listdir(fd):
        try:
            lst = os.lstat(name, dir_fd=fd)
            if stat.S_ISDIR(lst.st_mode):
                sub = open_dir(name, fd)
                try:
                    if mnt_id(sub) != mid:
                        raise Unsafe("nested mount")
                    own_dir(sub)
                finally:
                    os.close(sub)
            elif stat.S_ISREG(lst.st_mode) and lst.st_uid == 0:
                own_entry(fd, name, mid, uid, gid)
        except OSError as exc:
            warn(f"skipping {label}/{name}: {exc}")


try:
    ws_fd, ws_mid = open_abs_dir("/workspaces")
except FileNotFoundError:
    sys.exit(0)
except OSError as exc:
    warn(f"skipping /workspaces ownership repair: {exc}")
    sys.exit(0)
try:
    own_dir(ws_fd)
except OSError as exc:
    warn(f"cannot change owner of /workspaces: {exc}")
for name in os.listdir(ws_fd):
    label = f"/workspaces/{name}"
    try:
        lst = os.lstat(name, dir_fd=ws_fd)
        if stat.S_ISREG(lst.st_mode) and lst.st_uid == 0:
            own_entry(ws_fd, name, ws_mid, uid, gid)
        if not stat.S_ISDIR(lst.st_mode):
            continue
        fd = open_dir(name, ws_fd)
        try:
            mid = mnt_id(fd)
            if os.fstatvfs(fd).f_flag & os.ST_RDONLY:
                if os.fstat(fd).st_uid == 0:
                    warn(f"skipping read-only {label}")
                continue
            own_dir(fd)
            fix_workspace(fd, mid, label)
        finally:
            os.close(fd)
    except OSError as exc:
        warn(f"skipping {label}: {exc}")
PY
}

# Create/populate HOST_HOME from the image's /root skeleton and hand it to the
# host user. $1=home $2=uid $3=gid
prepare_host_home_safe() {
    _ca_python "$1" "$2" "$3" <<'PY'
home, uid, gid = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
name = home[len("/home/"):]

home_root_fd = open_dir("home", open_dir("/"))
try:
    home_root_mid = mnt_id(home_root_fd)
except OSError as exc:
    warn(f"skipping {home} preparation: {exc}")
    sys.exit(0)
try:
    home_fd, home_mid = ensure_dir(home_root_fd, name, home_root_mid, uid=uid, gid=gid, may_mount=True)
except OSError as exc:
    sys.stderr.write(f"coding-agent: cannot safely create {home}: {exc}\n")
    sys.exit(1)

root_fd, root_mid = open_abs_dir("/root")


def attempt(label, func, *args):
    try:
        func(*args)
    except OSError as exc:
        warn(f"skipping {home}/{label}: {exc}")


# --- A. skeleton files -------------------------------------------------------
def rewrite_paths(data):
    for sub in (".oh-my-zsh", ".local", ".opencode"):
        data = data.replace(f"/root/{sub}".encode(), f"{home}/{sub}".encode())
    return data


def copy_dotfile(dotfile, rewrite):
    if lstat_or_none(dotfile, home_fd) is None:
        if lstat_or_none(dotfile, root_fd) is None:
            return
        data, st = read_regular(root_fd, dotfile, root_mid)
        publish_new_file_noreplace(home_fd, dotfile, rewrite(data), stat.S_IMODE(st.st_mode), uid, gid)
        return
    data, st = read_regular(home_fd, dotfile, home_mid)
    new = rewrite(data)
    if new != data:
        replace_from_stat(home_fd, dotfile, new, st)


def copy_tree(src_fd, dst_fd):
    for entry in os.listdir(src_fd):
        st = os.lstat(entry, dir_fd=src_fd)
        if stat.S_ISLNK(st.st_mode):
            os.symlink(os.readlink(entry, dir_fd=src_fd), entry, dir_fd=dst_fd)
            os.chown(entry, uid, gid, dir_fd=dst_fd, follow_symlinks=False)
        elif stat.S_ISDIR(st.st_mode):
            os.mkdir(entry, 0o700, dir_fd=dst_fd)
            sfd, dfd = open_dir(entry, src_fd), open_dir(entry, dst_fd)
            try:
                copy_tree(sfd, dfd)
                os.fchown(dfd, uid, gid)
                os.fchmod(dfd, stat.S_IMODE(st.st_mode))
            finally:
                os.close(sfd)
                os.close(dfd)
        elif stat.S_ISREG(st.st_mode):
            sfd = os.open(entry, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=src_fd)
            try:
                dfd = os.open(entry, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600, dir_fd=dst_fd)
                try:
                    while chunk := os.read(sfd, 1048576):
                        write_all(dfd, chunk)
                    os.fchown(dfd, uid, gid)
                    os.fchmod(dfd, stat.S_IMODE(st.st_mode))
                finally:
                    os.close(dfd)
            finally:
                os.close(sfd)


def remove_tree(dir_fd, entry):
    fd = open_dir(entry, dir_fd)
    try:
        for child in os.listdir(fd):
            if stat.S_ISDIR(os.lstat(child, dir_fd=fd).st_mode):
                remove_tree(fd, child)
            else:
                os.unlink(child, dir_fd=fd)
    finally:
        os.close(fd)
    os.rmdir(entry, dir_fd=dir_fd)


def copy_oh_my_zsh():
    if lstat_or_none(".oh-my-zsh", home_fd) is None and lstat_or_none(".oh-my-zsh", root_fd) is not None:
        tmp = _tmp_name("oh-my-zsh")
        os.mkdir(tmp, 0o700, dir_fd=home_fd)
        try:
            src, dst = open_dir(".oh-my-zsh", root_fd), open_dir(tmp, home_fd)
            try:
                copy_tree(src, dst)
                os.fchown(dst, uid, gid)
                os.fchmod(dst, 0o755)
            finally:
                os.close(src)
                os.close(dst)
            rename_noreplace(home_fd, tmp, ".oh-my-zsh")
        except BaseException:
            remove_tree(home_fd, tmp)
            raise
    if lstat_or_none(".oh-my-zsh", home_fd) is not None:
        fd, _ = open_home_subdir(home_fd, home_mid, ".oh-my-zsh/cache/completions", uid=uid, gid=gid)
        os.close(fd)


GIT_DEFAULTS = (
    ("alias.st", "status"), ("alias.br", "branch"), ("color.ui", "auto"), ("core.pager", "delta"),
    ("delta.side-by-side", "true"), ("worktree.useRelativePaths", "true"),
)


def add_git_defaults(data):
    if re.search(rb"alias.*st", data) or re.search(rb"(?m)^\s*st\s*=", data):
        return data
    return git_config_edit(data, GIT_DEFAULTS, only_missing=True)


for dotfile in (".zshrc", ".profile", ".zprofile", ".zshenv"):
    attempt(dotfile, copy_dotfile, dotfile, rewrite_paths)
attempt(".tmux.conf", copy_dotfile, ".tmux.conf", lambda data: data)
attempt(".gitconfig", copy_dotfile, ".gitconfig", add_git_defaults)
attempt(".oh-my-zsh", copy_oh_my_zsh)


# --- B. directories tools expect to exist ------------------------------------
def make_dir(rel):
    fd, _ = open_home_subdir(home_fd, home_mid, rel, uid=uid, gid=gid)
    os.close(fd)


for rel in (".cache", ".local/bin", ".local/share/nvim", ".local/state", ".config/opencode", ".config/nvim",
            ".agents/skills", ".claude_setting", ".codex", ".opencode"):
    attempt(rel, make_dir, rel)

# --- C. ownership ------------------------------------------------------------
skipped = []


def own_dir(fd):
    st = os.fstat(fd)
    if (st.st_uid, st.st_gid) != (uid, gid):
        os.fchown(fd, uid, gid)
        os.fchmod(fd, stat.S_IMODE(st.st_mode))


def own_tree(fd, mid, prefix):
    own_dir(fd)
    for entry in os.listdir(fd):
        rel = f"{prefix}{entry}"
        if rel == ".ssh":
            continue
        try:
            lst = os.lstat(entry, dir_fd=fd)
            if stat.S_ISDIR(lst.st_mode):
                sub = open_dir(entry, fd)
                try:
                    sub_mid = mnt_id(sub)
                    if sub_mid != mid:
                        if rel not in MANAGED_HOME_ROOTS:
                            raise Unsafe("separate mount")
                        if os.fstatvfs(sub).f_flag & os.ST_RDONLY:
                            raise Unsafe("read-only mount")
                    own_tree(sub, sub_mid, f"{rel}/")
                finally:
                    os.close(sub)
            elif stat.S_ISREG(lst.st_mode) and (lst.st_uid, lst.st_gid) != (uid, gid):
                own_entry(fd, entry, mid, uid, gid)
        except OSError as exc:
            skipped.append(f"{rel}: {exc}")


try:
    own_tree(home_fd, home_mid, "")
except OSError as exc:
    skipped.append(f".: {exc}")
for item in skipped[:10]:
    warn(f"ownership unchanged for {home}/{item}")
if len(skipped) > 10:
    warn(f"ownership unchanged for {len(skipped) - 10} more entries under {home}")
PY
}

# Refuse to drop privileges when the host user could alter the pinned Codex
# package, its managed policy, or the RTK templates.
verify_codex_protected_paths() {
    if [ "$(stat -c '%u:%g:%a' /opt 2>/dev/null)" != "0:0:1777" ]; then
        echo "coding-agent: /opt must be root:root 1777 before dropping privileges" >&2
        return 1
    fi
    if [ -e /opt/codex ] || [ -L /opt/codex ] || [ -e /etc/codex ] || [ -L /etc/codex ]; then
        if [ "$(stat -c '%u:%g:%a:%F' /etc/codex 2>/dev/null)" != "0:0:755:directory" ] ||
           [ "$(stat -c '%u:%g:%a:%F' /etc/codex/requirements.toml 2>/dev/null)" != "0:0:644:regular file" ]; then
            echo "coding-agent: /etc/codex/requirements.toml must be root-owned and read-only to other users" >&2
            return 1
        fi
        _verify_root_owned_tree /opt/codex || return 1
    fi
    if [ -e /opt/rtk ] || [ -L /opt/rtk ]; then
        _verify_root_owned_tree /opt/rtk || return 1
    fi
}

_verify_root_owned_tree() {
    if [ "$(stat -c '%u:%g:%a:%F' "$1" 2>/dev/null)" != "0:0:755:directory" ] ||
       [ -n "$(find "$1" \( ! -uid 0 -o ! -gid 0 -o ! -type l -perm /022 \) -print -quit 2>&1)" ]; then
        echo "coding-agent: $1 must be root-owned and read-only to other users" >&2
        return 1
    fi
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
    validate_host_home "$HOST_HOME" || return 1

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
        # Point at the new home without moving the old one: usermod -m follows
        # paths as root. prepare_host_home_safe populates HOST_HOME instead.
        usermod -d "$HOST_HOME" -s /bin/zsh "$HOST_USER" 2>/dev/null || true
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
            useradd -M -u "$HOST_UID" -g "$host_group" -s /bin/zsh -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || \
            useradd -M -u "$HOST_UID" -g "$HOST_GID" -s /bin/zsh -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || \
            useradd -M -u "$HOST_UID" -s /bin/zsh -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || \
            useradd -M -u "$HOST_UID" -s /bin/bash -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || true
        else
            # User already exists (same name, different UID) — fix its UID/GID/home
            usermod -u "$HOST_UID" -g "$HOST_GID" -d "$HOST_HOME" -s /bin/zsh "$HOST_USER" 2>/dev/null || \
            usermod -u "$HOST_UID" -d "$HOST_HOME" "$HOST_USER" 2>/dev/null || true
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

    prepare_host_home_safe "$HOST_HOME" "$HOST_UID" "$HOST_GID" || return 1

    export HOME="$HOST_HOME"
    export USER="$HOST_USER"
    export LOGNAME="$HOST_USER"

    # nvim/herdr-core 等在 host-user 下必須指向可寫的 /opt 或 $HOME。
    sanitize_xdg_env
    export GH_CONFIG_DIR="${GH_CONFIG_DIR:-/opt/gh}"

    fix_opt_writable_tree_safe "$HOST_UID" "$HOST_GID"
    ensure_safe_xdg_dirs "${HOST_UID}:${HOST_GID}"
    fix_workspaces_ownership_safe "$HOST_UID" "$HOST_GID"

    # Prepare herdr-core state ownership and 0700 perms as root before exec gosu.
    if [ "${CODING_AGENT_PREPARE_HC_STATE:-false}" = "true" ]; then
        prepare_herdr_core_state "${HOST_UID}:${HOST_GID}" || return 1
    fi

    verify_codex_protected_paths || return 1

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

    sanitize_xdg_env
    ensure_safe_xdg_dirs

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

    init_home_agent_links_safe "$_home"
    align_codex_daemon_package "$_home"

    sanitize_git_config_global "$_home"
    configure_git_identity_safe "$_home"
    configure_git_credentials
    initialize_rtk "$_home"
}

# HOME directories, link slots and instruction files shared by every tool.
# Existing user content is never overwritten; anything unexpected is reported.
init_home_agent_links_safe() {
    _ca_python "$1" <<'PY' || true
home = sys.argv[1].rstrip("/") or "/"
try:
    home_fd, home_mid = open_abs_dir(home, create_leaf=True)
except OSError as exc:
    warn(f"skipping HOME initialization for {home}: {exc}")
    sys.exit(0)


def attempt(label, func, *args):
    try:
        return func(*args)
    except OSError as exc:
        warn(f"leaving {label} unchanged: {exc}")
        return None


def link_slot(dir_fd, name, label, target, also=()):
    lst = lstat_or_none(name, dir_fd)
    if lst is None:
        try:
            os.symlink(target, name, dir_fd=dir_fd)
            return
        except FileExistsError:
            lst = os.lstat(name, dir_fd=dir_fd)
    if not stat.S_ISLNK(lst.st_mode):
        raise Unsafe(f"exists and is not a symlink to {target}")
    found = os.readlink(name, dir_fd=dir_fd)
    if found != target and found not in also:
        raise Unsafe(f"symlink points to {found}, expected {target}")


def instruction_file(dir_fd, mid, name):
    line = f"@{INSTRUCTIONS}\n".encode()
    lst = lstat_or_none(name, dir_fd)
    if lst is None and publish_new_file_noreplace(dir_fd, name, line, 0o644):
        return
    lst = os.lstat(name, dir_fd=dir_fd)
    if stat.S_ISLNK(lst.st_mode) and os.readlink(name, dir_fd=dir_fd) == INSTRUCTIONS:
        return
    data, st = read_regular(dir_fd, name, mid)
    if b"coding-agent/instructions" not in data:
        replace_from_stat(dir_fd, name, data + b"\n" + line, st)


def subdir(rel):
    return attempt(f"{home}/{rel}", open_home_subdir, home_fd, home_mid, rel)


has_instructions = os.path.isfile(INSTRUCTIONS)
subdir(".agents/skills")
subdir(".config/openspec")
opencode = subdir(".config/opencode")
codex = subdir(".codex")
claude = subdir(".claude_setting/claude")

if claude:
    attempt(f"{home}/.claude", link_slot, home_fd, ".claude", ".claude",
            f"{home}/.claude_setting/claude", ("/root/.claude_setting/claude",))
    attempt(f"{home}/.claude_setting/claude/skills", link_slot, claude[0], "skills", "skills", f"{home}/.agents/skills")
own_json = f"{home}/.claude_setting/.claude.json"
root_json = "/root/.claude_setting/.claude.json"
target, other = own_json, root_json
if not os.path.isfile(own_json) and os.path.isfile(root_json):
    target, other = root_json, own_json
attempt(f"{home}/.claude.json", link_slot, home_fd, ".claude.json", ".claude.json", target, (other,))

if has_instructions:
    if opencode:
        attempt(f"{home}/.config/opencode/AGENTS.md", link_slot, opencode[0], "AGENTS.md", "AGENTS.md", INSTRUCTIONS)
    if codex:
        attempt(f"{home}/.codex/AGENTS.md", instruction_file, codex[0], codex[1], "AGENTS.md")
    if claude:
        attempt(f"{home}/.claude_setting/claude/CLAUDE.md", instruction_file, claude[0], claude[1], "CLAUDE.md")

    def opt_opencode():
        opt_fd, opt_mid = open_opt()
        fd, _ = ensure_dir(opt_fd, "opencode", opt_mid)
        link_slot(fd, "AGENTS.md", "AGENTS.md", INSTRUCTIONS)

    attempt("/opt/opencode/AGENTS.md", opt_opencode)

# Compatibility: volumes mounted at /root while HOME is elsewhere.
if home != "/root":
    def legacy_link(rel):
        parent, _, leaf = rel.rpartition("/")
        if not os.path.exists(f"/root/{rel}"):
            return
        fd = open_home_subdir(home_fd, home_mid, parent)[0] if parent else home_fd
        if lstat_or_none(leaf, fd) is None:
            os.symlink(f"/root/{rel}", leaf, dir_fd=fd)

    for rel in (*MANAGED_HOME_ROOTS, ".ssh"):
        attempt(f"{home}/{rel}", legacy_link, rel)
    if os.geteuid() == 0 and os.path.isdir(f"{home}/.ssh") and not os.path.lexists("/root/.ssh"):
        attempt("/root/.ssh", os.symlink, f"{home}/.ssh", "/root/.ssh")
PY
}

# Git treats an empty GIT_CONFIG_GLOBAL as an error and any other value as the
# only global config, so keep only the literal $HOME/.gitconfig.
sanitize_git_config_global() {
    if [ "${GIT_CONFIG_GLOBAL+x}" = "x" ] && [ "$GIT_CONFIG_GLOBAL" != "$1/.gitconfig" ]; then
        echo "coding-agent: warning: ignoring GIT_CONFIG_GLOBAL='$GIT_CONFIG_GLOBAL' (only $1/.gitconfig is supported)" >&2
        unset GIT_CONFIG_GLOBAL
    fi
}

configure_git_identity_safe() {
    if [ -z "${GIT_USER_NAME:-}" ] && [ -z "${GIT_USER_EMAIL:-}" ]; then
        return 0
    fi
    _ca_python "$1" <<'PY' || true
home = sys.argv[1]
pairs = [(key, os.environ[var]) for key, var in (("user.name", "GIT_USER_NAME"), ("user.email", "GIT_USER_EMAIL"))
         if os.environ.get(var)]
try:
    home_fd, home_mid = open_abs_dir(home)
    if lstat_or_none(".gitconfig", home_fd) is None:
        if not publish_new_file_noreplace(home_fd, ".gitconfig", git_config_edit(b"", pairs), 0o644):
            raise Unsafe("created concurrently")
    else:
        data, st = read_regular(home_fd, ".gitconfig", home_mid)
        new = git_config_edit(data, pairs)
        if new != data:
            replace_from_stat(home_fd, ".gitconfig", new, st)
except OSError as exc:
    warn(f"Git identity not written to {home}/.gitconfig: {exc}")
PY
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
    if [ ! -d /opt/rtk/templates ]; then
        return 0
    fi
    sync_rtk_templates_safe "$1"
}

# Merge the RTK templates baked into the image. Runs synchronously with no
# child processes, so it can leave neither zombies nor open pipes behind.
sync_rtk_templates_safe() {
    _ca_python "$1" <<'PY' || true
import decimal

home = sys.argv[1].rstrip("/") or "/"
TEMPLATES = "/opt/rtk/templates"
RTK_BINS = ("rtk", "/usr/local/bin/rtk")


class BudgetExceeded(BaseException):
    pass


def on_alarm(signum, frame):
    raise BudgetExceeded()


def template(rel):
    fd = os.open(f"{TEMPLATES}/{rel}", os.O_RDONLY | os.O_NOFOLLOW)
    try:
        return read_bounded_fd(fd)
    finally:
        os.close(fd)


def attempt(label, func, *args):
    try:
        func(*args)
    except OSError as exc:
        warn(f"RTK: leaving {label} unchanged: {exc}")


# --- JSON helpers ------------------------------------------------------------
def need(cond, msg):
    if not cond:
        raise Unsafe(f"unexpected structure: {msg}")


def unique_object(pairs):
    obj = dict(pairs)
    need(len(obj) == len(pairs), "duplicate JSON keys")
    return obj


def reject_constant(value):
    raise ValueError(f"invalid constant {value}")


def lossless_float(text):
    # Rewriting the file must not alter the user's numbers (1e400 -> Infinity).
    value = float(text)
    try:
        exact = math.isfinite(value) and decimal.Decimal(text) == decimal.Decimal(repr(value))
    except ArithmeticError:
        exact = False
    need(exact, f"number {text[:40]} cannot be preserved")
    return value


def parse_json(data):
    try:
        doc = json.loads(data.decode("utf-8"), object_pairs_hook=unique_object,
                         parse_float=lossless_float, parse_constant=reject_constant)
    except (ValueError, RecursionError) as exc:
        raise Unsafe(f"invalid JSON: {exc}") from exc
    need(isinstance(doc, dict), "top level is not an object")
    return doc


def dump_json(doc):
    # Stream so that deeply nested input cannot expand far past the limit.
    out = bytearray()
    try:
        for chunk in json.JSONEncoder(indent=2, ensure_ascii=False, allow_nan=False).iterencode(doc):
            out += chunk.encode("utf-8")
            if len(out) >= MAX_BYTES:
                raise Unsafe(f"merged JSON would exceed {MAX_BYTES} bytes")
    except (ValueError, RecursionError) as exc:
        raise Unsafe(f"cannot serialize JSON: {exc}") from exc
    return bytes(out + b"\n")


def is_str_list(v):
    return isinstance(v, list) and all(isinstance(x, str) for x in v)


def is_str_map(v):
    return isinstance(v, dict) and all(isinstance(x, str) for x in v.values())


def is_pos_number(v):
    if isinstance(v, float):
        return math.isfinite(v) and v > 0
    return isinstance(v, int) and not isinstance(v, bool) and v > 0


def check_optional(entry, checks):
    for key, ok in checks.items():
        if key in entry:
            need(ok(entry[key]), f"invalid {key!r}")


def mentions_rtk_hook(text):
    return all(re.search(rf"(?<![\w.-]){word}(?![\w.-])", text) for word in ("rtk", "hook"))


def plain_env_cwd(entry):
    return entry.get("env") in (None, {}) and entry.get("cwd") in (None, ".")


def hooks_of(doc):
    hooks = doc.get("hooks", {})
    need(isinstance(hooks, dict), "'hooks' is not an object")
    return hooks


def should_merge(equiv, other):
    """True to append the template, False when already installed."""
    if other or equiv > 1:
        raise Unsafe("it already contains customized, wrapped or duplicate RTK hooks")
    return equiv == 0


# --- Codex / Claude ----------------------------------------------------------
MATCHER_CHECKS = {
    "args": is_str_list, "if": lambda v: isinstance(v, str), "timeout": is_pos_number,
    "async": lambda v: isinstance(v, bool), "env": is_str_map, "cwd": lambda v: isinstance(v, str),
}


def matcher_hook_kind(agent, group, h):
    """Classify one hook as 'equiv', 'other' (any other RTK use) or None."""
    if h["type"] != "command":
        return None
    keys = {"type", "command", "timeout", "async", "env", "cwd"}
    if "args" in h:
        exact = h["command"] in RTK_BINS and h["args"] == ["hook", agent] and agent == "claude"
        text = " ".join([h["command"], *h["args"]])
        keys.add("args")
    else:
        exact = h["command"].strip() in [f"{b} hook {agent}" for b in RTK_BINS]
        text = h["command"]
    if not exact:
        return "other" if mentions_rtk_hook(text) else None
    if set(group) == {"matcher", "hooks"} and group["matcher"] == "Bash" and set(h) <= keys \
            and h.get("async") is not True and h.get("timeout", 5) >= 5 and plain_env_cwd(h):
        return "equiv"
    return "other"


def merge_matcher_hooks(agent, doc):
    groups = hooks_of(doc).get("PreToolUse", [])
    need(isinstance(groups, list), "'PreToolUse' is not an array")
    kinds = []
    for group in groups:
        need(isinstance(group, dict), "'PreToolUse' item is not an object")
        need(isinstance(group.get("matcher", ""), str), "'matcher' is not a string")
        items = group.get("hooks", [])
        need(isinstance(items, list), "matcher 'hooks' is not an array")
        for h in items:
            need(isinstance(h, dict) and isinstance(h.get("type"), str), "hook has no string 'type'")
            need(h["type"] != "command" or isinstance(h.get("command"), str), "hook has no string 'command'")
            check_optional(h, MATCHER_CHECKS)
            kinds.append(matcher_hook_kind(agent, group, h))
    if not should_merge(kinds.count("equiv"), kinds.count("other")):
        return False
    entry = {"type": "command", "command": f"rtk hook {agent}"}
    groups = doc.setdefault("hooks", {}).setdefault("PreToolUse", [])
    for group in groups:
        if set(group) == {"matcher", "hooks"} and group["matcher"] == "Bash":
            group["hooks"].append(entry)
            break
    else:
        groups.append({"matcher": "Bash", "hooks": [entry]})
    return True


# --- Copilot -----------------------------------------------------------------
COPILOT_CHECKS = {
    "cwd": lambda v: isinstance(v, str), "env": is_str_map, "timeout": is_pos_number, "timeoutSec": is_pos_number,
}
SHELL_KEYS = ("command", "bash", "powershell")


def linux_shell_cmd(entry):
    return entry.get("bash", entry.get("command"))


def copilot_entry_kind(entry):
    need(isinstance(entry, dict), "hook is not an object")
    kind = entry.get("type", "command")
    need(isinstance(kind, str), "'type' is not a string")
    check_optional(entry, COPILOT_CHECKS)
    if kind != "command":
        return None
    keys = {"type", "cwd", "env", "timeout", "timeoutSec"}
    if "exec" in entry:
        need(isinstance(entry["exec"], str), "'exec' is not a string")
        need(is_str_list(entry.get("args", [])), "'args' is not an array of strings")
        need(not any(k in entry for k in SHELL_KEYS), "'exec' combined with a shell command")
        exact = entry["exec"] in RTK_BINS and entry.get("args") == ["hook", "copilot"]
        text = " ".join([entry["exec"], *entry.get("args", [])])
        keys |= {"exec", "args"}
    else:
        need("args" not in entry, "'args' without 'exec'")
        need(any(k in entry for k in SHELL_KEYS), "hook has no command")
        need(all(isinstance(entry[k], str) for k in SHELL_KEYS if k in entry), "shell command is not a string")
        text = linux_shell_cmd(entry)
        if text is None:
            return None
        exact = text.strip() in [f"{b} hook copilot" for b in RTK_BINS]
        keys |= set(SHELL_KEYS)
    if not exact:
        return "other" if mentions_rtk_hook(text) else None
    timeout = entry.get("timeoutSec", entry.get("timeout", 5))
    return "equiv" if set(entry) <= keys and plain_env_cwd(entry) and timeout >= 5 else "other"


def copilot_kinds(doc, hook_file=True):
    """Validate a document; returns (PreToolUse kinds, preToolUse kinds)."""
    if hook_file and "version" in doc:
        need(type(doc["version"]) is int and doc["version"] == 1, "unsupported 'version'")
    result = []
    for event in ("PreToolUse", "preToolUse"):
        entries = hooks_of(doc).get(event, [])
        need(isinstance(entries, list), f"{event!r} is not an array")
        result.append([copilot_entry_kind(e) for e in entries])
    return result


def open_existing(dir_fd, name, mid):
    try:
        fd = open_dir(name, dir_fd)
    except FileNotFoundError:
        return None
    try:
        if mnt_id(fd) != mid:
            raise Unsafe(f"{name} is a separate mount")
        return fd
    except BaseException:
        os.close(fd)
        raise


def copilot_preflight():
    """Read-only scan of other user-level Copilot hooks: (state, reasons)."""
    undeterminable, rtk = [], []

    def scan(dir_fd, name, hook_file):
        try:
            data, _ = read_regular(dir_fd, name, home_mid)
            if any(k for kinds in copilot_kinds(parse_json(data), hook_file) for k in kinds):
                rtk.append(f"{name} already runs RTK")
        except OSError as exc:
            undeterminable.append(f"{name}: {exc}")

    copilot_fd = hooks_fd = None
    try:
        copilot_fd = open_existing(home_fd, ".copilot", home_mid)
        if copilot_fd is not None:
            if lstat_or_none("settings.json", copilot_fd) is not None:
                scan(copilot_fd, "settings.json", False)
            hooks_fd = open_existing(copilot_fd, "hooks", home_mid)
        if hooks_fd is not None:
            names = sorted(n for n in os.listdir(hooks_fd) if n.endswith(".json") and n != "rtk-rewrite.json")
            if len(names) > 64:
                undeterminable.append(f"{len(names)} hook files exceed the limit of 64")
            for name in names[:64]:
                scan(hooks_fd, name, True)
    except OSError as exc:
        undeterminable.append(str(exc))
    finally:
        for fd in (copilot_fd, hooks_fd):
            if fd is not None:
                os.close(fd)
    state = "undeterminable" if undeterminable else "has_rtk" if rtk else "clean"
    return state, "; ".join(undeterminable + rtk)


def require_clean():
    state, reasons = copilot_preflight()
    if state != "clean":
        raise Unsafe(f"existing Copilot hooks are {state} ({reasons})")


def merge_copilot(doc):
    pascal, camel = copilot_kinds(doc)
    hooks = hooks_of(doc)
    need("preToolUse" not in hooks or "PreToolUse" in hooks, "only 'preToolUse' is defined")
    other = pascal.count("other") + sum(1 for k in camel if k)
    if not should_merge(pascal.count("equiv"), other):
        return False
    doc.setdefault("version", 1)
    doc.setdefault("hooks", {}).setdefault("PreToolUse", []).append(
        {"type": "command", "command": "rtk hook copilot", "cwd": ".", "timeout": 5})
    return True


def sync_copilot():
    custom = os.environ.get("COPILOT_HOME")
    if custom and custom != f"{home}/.copilot":
        warn(f"RTK: COPILOT_HOME={custom} is not managed; skipping Copilot templates")
        return
    # Nothing, not even a missing directory, may be created unless this is clean.
    require_clean()
    hooks_fd, _ = open_home_subdir(home_fd, home_mid, ".copilot/hooks")
    require_clean()
    # A rejected hook file leaves all of .copilot alone, instructions included.
    sync_json(hooks_fd, home_mid, "rtk-rewrite.json", "copilot/hooks/rtk-rewrite.json", merge_copilot)
    copilot_fd, _ = open_home_subdir(home_fd, home_mid, ".copilot")
    attempt(f"{home}/.copilot/copilot-instructions.md", sync_static, copilot_fd, home_mid,
            "copilot-instructions.md", "copilot/copilot-instructions.md")


# --- Generic sync ------------------------------------------------------------
def sync_json(dir_fd, mid, name, rel, merge):
    if lstat_or_none(name, dir_fd) is None and publish_new_file_noreplace(dir_fd, name, template(rel), 0o600):
        return
    data, st = read_regular(dir_fd, name, mid)
    doc = parse_json(data)
    if merge(doc):
        replace_from_stat(dir_fd, name, dump_json(doc), st)


def sync_static(dir_fd, mid, name, rel):
    want = template(rel)
    if lstat_or_none(name, dir_fd) is None and publish_new_file_noreplace(dir_fd, name, want, 0o644):
        return
    data, _ = read_regular(dir_fd, name, mid)
    if data != want:
        raise Unsafe("it differs from the image's RTK template (remove it and restart to refresh)")


def sync_reference(dir_fd, mid, name, ref):
    lst = lstat_or_none(name, dir_fd)
    if lst is not None and stat.S_ISLNK(lst.st_mode) and os.readlink(name, dir_fd=dir_fd) == INSTRUCTIONS:
        return
    line = f"@{ref}".encode()
    if lst is None and publish_new_file_noreplace(dir_fd, name, line + b"\n", 0o644):
        return
    data, st = read_regular(dir_fd, name, mid)
    if line not in [x.strip() for x in data.splitlines()]:
        sep = b"" if not data or data.endswith(b"\n") else b"\n"
        replace_from_stat(dir_fd, name, data + sep + b"\n" + line + b"\n", st)


def sync_matcher_agent(agent, rel, json_name, md_name, ref):
    fd, mid = open_home_subdir(home_fd, home_mid, rel)
    base = f"{home}/{rel}"
    attempt(f"{base}/RTK.md", sync_static, fd, mid, "RTK.md", f"{agent}/RTK.md")
    attempt(f"{base}/{json_name}", sync_json, fd, mid, json_name, f"{agent}/{json_name}",
            lambda doc: merge_matcher_hooks(agent, doc))
    attempt(f"{base}/{md_name}", sync_reference, fd, mid, md_name, ref)


def sync_opencode():
    fd, mid = open_home_subdir(home_fd, home_mid, ".config/opencode/plugins")
    sync_static(fd, mid, "rtk.ts", "opencode/rtk.ts")


signal.signal(signal.SIGALRM, on_alarm)
try:
    signal.setitimer(signal.ITIMER_REAL, SYNC_BUDGET)
    home_fd, home_mid = open_abs_dir(home)
    attempt(f"{home}/.codex", sync_matcher_agent, "codex", ".codex", "hooks.json", "AGENTS.md",
            f"{home}/.codex/RTK.md")
    attempt(f"{home}/.claude_setting/claude", sync_matcher_agent, "claude", ".claude_setting/claude",
            "settings.json", "CLAUDE.md", "RTK.md")
    attempt(f"{home}/.copilot", sync_copilot)
    attempt(f"{home}/.config/opencode/plugins/rtk.ts", sync_opencode)
    signal.setitimer(signal.ITIMER_REAL, 0)
except BudgetExceeded:
    warn(f"RTK: template sync exceeded {SYNC_BUDGET:g}s; remaining files left unchanged")
except OSError as exc:
    warn(f"RTK: template sync skipped: {exc}")
PY
}

# Point the Codex daemon package at the image's copy so the daemon runs the
# pinned release instead of copying ~428 MB into CODEX_HOME. Never fatal, and
# never removes existing releases/ or user files.
align_codex_daemon_package() {
    if [ ! -x /opt/codex/packages/standalone/current/bin/codex ]; then
        return 0
    fi
    _ca_python "$1" "${CODEX_HOME:-$1/.codex}" <<'PY' || true
import fcntl

home, codex_home = sys.argv[1:3]
TARGET = "/opt/codex/packages/standalone/current"
euid = os.geteuid()


def check_ancestor(fd, path):
    st = os.fstat(fd)
    sticky_root = (st.st_uid, st.st_gid) == (0, 0) and st.st_mode & stat.S_ISVTX
    if st.st_uid not in (0, euid) or (st.st_mode & 0o022 and not sticky_root):
        raise Unsafe(f"{path} is not trusted (uid={st.st_uid}, mode={stat.S_IMODE(st.st_mode):o})")


def check_owned(fd, path):
    st = os.fstat(fd)
    if st.st_uid != euid or st.st_mode & 0o022:
        raise Unsafe(f"{path} is not exclusively owned by uid {euid} (uid={st.st_uid}, mode={stat.S_IMODE(st.st_mode):o})")


def check_mount(fd, leaf_fd, path):
    if mnt_id(fd) != mnt_id(leaf_fd):
        raise Unsafe(f"{path} is a separate mount")


def open_or_create(name, dir_fd, leaf_fd, walked):
    try:
        return open_dir(name, dir_fd)
    except FileNotFoundError:
        if leaf_fd is not None:
            check_mount(dir_fd, leaf_fd, walked)
        try:
            os.mkdir(name, 0o755, dir_fd=dir_fd)
        except FileExistsError:
            pass
        return open_dir(name, dir_fd)


def open_daemon_dir(path):
    parts = split_abs(path)
    need_leaf = parts.pop() if parts else None
    if need_leaf is None:
        raise Unsafe("CODEX_HOME must not be /")
    fd, walked = open_dir("/"), ""
    check_ancestor(fd, "/")
    for part in parts:
        fd = open_dir(part, fd)
        walked += f"/{part}"
        check_ancestor(fd, walked)
    leaf_fd = None
    for part in (need_leaf, "packages", "app-server-daemon"):
        fd = open_or_create(part, fd, leaf_fd, walked)
        walked += f"/{part}"
        check_owned(fd, walked)
        if leaf_fd is None:
            leaf_fd = fd
    return fd, leaf_fd


def current_state(dfd):
    lst = lstat_or_none("current", dfd)
    if lst is None:
        return "missing"
    if not stat.S_ISLNK(lst.st_mode):
        raise Unsafe("current exists and is not a symlink")
    return "aligned" if os.readlink("current", dir_fd=dfd) == TARGET else "other"


def check_lock(st):
    if not stat.S_ISREG(st.st_mode) or st.st_uid != euid or st.st_nlink != 1:
        raise Unsafe("install.lock is not a single-link regular file owned by the current user")


def open_lock(dfd):
    # The same lock file is used by Codex itself and its install.sh.
    try:
        return os.open("install.lock", os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW, 0o600, dir_fd=dfd)
    except FileExistsError:
        pass
    pfd = os.open("install.lock", PFLAGS, dir_fd=dfd)
    try:
        st = os.fstat(pfd)
        check_lock(st)
        lfd = reopen_pinned(pfd, st, mnt_id(dfd), os.O_RDWR)
    finally:
        os.close(pfd)
    if stat.S_IMODE(os.fstat(lfd).st_mode) != 0o600:
        os.fchmod(lfd, 0o600)
    return lfd


def acquire(dfd):
    deadline = time.monotonic() + 2.0
    lfd = open_lock(dfd)
    while True:
        try:
            fcntl.flock(lfd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.monotonic() >= deadline:
                raise Unsafe("timed out waiting for install.lock") from None
            time.sleep(0.05)
    lst = os.lstat("install.lock", dir_fd=dfd)
    check_lock(lst)
    if not same_inode(lst, os.fstat(lfd)):
        raise Unsafe("install.lock was replaced")
    return lfd


try:
    path = codex_home
    if path == f"{home}/.codex" and os.path.islink(path) and os.readlink(path) == "/root/.codex":
        path = "/root/.codex"
    daemon_fd, leaf_fd = open_daemon_dir(path)
    if current_state(daemon_fd) != "aligned":
        check_mount(daemon_fd, leaf_fd, f"{path}/packages/app-server-daemon")
        lock_fd = acquire(daemon_fd)
        state = current_state(daemon_fd)
        if state == "missing":
            os.symlink(TARGET, "current", dir_fd=daemon_fd)
        elif state == "other":
            tmp = f".current.align.{os.getpid()}.{secrets.token_hex(4)}"
            try:
                os.symlink(TARGET, tmp, dir_fd=daemon_fd)
                current_state(daemon_fd)
                os.replace(tmp, "current", src_dir_fd=daemon_fd, dst_dir_fd=daemon_fd)
            finally:
                _unlink_quiet(daemon_fd, tmp)
except OSError as exc:
    warn(f"Codex daemon package under {codex_home} not aligned with the image: {exc}")
PY
}
