"""Cross-platform OS primitives shared by z-agent Python modules.

POSIX keeps native fcntl.flock, os.killpg, and os.symlink behavior. Windows
uses Win32 LockFileEx, OpenProcess, taskkill, and UTF-8 stdio so all scripts
run natively without Git Bash or external packages.
"""
import contextlib
import errno
import os
import socket
import stat
import subprocess
import sys
import time
import unicodedata

IS_WINDOWS = sys.platform == "win32"

if not IS_WINDOWS:
    import fcntl
    import signal
else:
    import ctypes
    from ctypes import wintypes
    import msvcrt

    _kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _LOCKFILE_FAIL_IMMEDIATELY = 0x00000001
    _LOCKFILE_EXCLUSIVE_LOCK = 0x00000002
    _ERROR_LOCK_VIOLATION = 33
    _ERROR_IO_PENDING = 997
    _PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
    _ERROR_ACCESS_DENIED = 5
    _STILL_ACTIVE = 259
    _FILE_ATTRIBUTE_REPARSE_POINT = 0x0400

    class _OVERLAPPED(ctypes.Structure):
        _fields_ = [
            ("Internal", ctypes.c_void_p),
            ("InternalHigh", ctypes.c_void_p),
            ("Offset", wintypes.DWORD),
            ("OffsetHigh", wintypes.DWORD),
            ("hEvent", wintypes.HANDLE),
        ]

    _kernel32.LockFileEx.argtypes = [
        wintypes.HANDLE, wintypes.DWORD, wintypes.DWORD,
        wintypes.DWORD, wintypes.DWORD, ctypes.POINTER(_OVERLAPPED),
    ]
    _kernel32.LockFileEx.restype = wintypes.BOOL
    _kernel32.UnlockFileEx.argtypes = [
        wintypes.HANDLE, wintypes.DWORD,
        wintypes.DWORD, wintypes.DWORD, ctypes.POINTER(_OVERLAPPED),
    ]
    _kernel32.UnlockFileEx.restype = wintypes.BOOL
    _kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    _kernel32.OpenProcess.restype = wintypes.HANDLE
    _kernel32.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
    _kernel32.GetExitCodeProcess.restype = wintypes.BOOL
    _kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    _kernel32.CloseHandle.restype = wintypes.BOOL


def ensure_utf8_stdio():
    """Reconfigure stdout and stderr to UTF-8 so non-ASCII output never fails on legacy codepages."""
    for stream in (sys.stdout, sys.stderr):
        if stream is None:
            continue
        enc = (getattr(stream, "encoding", "") or "").lower().replace("_", "-")
        if enc != "utf-8" and hasattr(stream, "reconfigure"):
            try:
                stream.reconfigure(encoding="utf-8", errors="replace")
            except (OSError, ValueError):
                pass


def home_dir():
    """Return the user's home directory, honoring HOME on Windows so test isolation works."""
    if IS_WINDOWS:
        env_home = os.environ.get("HOME")
        if env_home:
            return os.path.normpath(env_home)
    return os.path.expanduser("~")


def expand_user(path):
    """Expand a leading ~ or ~/ using home_dir() without touching ~user paths."""
    if not path:
        return path
    if path == "~":
        return home_dir()
    if path.startswith("~/") or (IS_WINDOWS and path.startswith("~\\")):
        return os.path.join(home_dir(), path[2:])
    return os.path.expanduser(path)


def strip_win_prefix(path):
    """Remove Win32 extended-length path prefixes returned by os.readlink or realpath."""
    if not IS_WINDOWS or not path:
        return path
    if path.startswith("\\\\?\\UNC\\"):
        return "\\\\" + path[8:]
    if path.startswith("\\\\?\\"):
        return path[4:]
    return path


def canon_path(path):
    """Return NFC-normalized realpath with ~ expanded and Win32 extended prefixes stripped."""
    if not path:
        return ""
    real = strip_win_prefix(os.path.realpath(expand_user(path)))
    return unicodedata.normalize("NFC", real)


def path_key(path):
    """Return a canonical comparison key, case-folded on Windows."""
    c = canon_path(path)
    return os.path.normcase(c) if IS_WINDOWS else c


def same_path(a, b):
    if not a or not b:
        return False
    return path_key(a) == path_key(b)


def short_path(path):
    """Replace a leading home directory (logical or realpath) with ~ using forward slashes on Windows."""
    if not path:
        return path
    home = home_dir()
    home_real = canon_path(home)
    candidates = [home] if home_real == home else [home, home_real]
    if IS_WINDOWS:
        p_norm = os.path.normpath(strip_win_prefix(path))
        p_cmp = os.path.normcase(p_norm)
        for cand in candidates:
            h_norm = os.path.normpath(strip_win_prefix(cand))
            h_cmp = os.path.normcase(h_norm)
            if p_cmp == h_cmp:
                return "~"
            if p_cmp.startswith(h_cmp + os.sep):
                return "~/" + p_norm[len(h_norm) + 1:].replace("\\", "/")
        return path
    for cand in candidates:
        if path == cand or path.startswith(cand + os.sep):
            return "~" + path[len(cand):]
    return path


def posix_relpath(path, start):
    """Return a forward-slash relative path for git pathspecs, revisions, and reports."""
    return os.path.relpath(path, start).replace("\\", "/")


def is_link(path):
    """Return True for symlinks and, on Windows, NTFS directory junctions."""
    if os.path.islink(path):
        return True
    if not IS_WINDOWS:
        return False
    if hasattr(os.path, "isjunction"):
        return os.path.isjunction(path)
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return bool(getattr(st, "st_file_attributes", 0) & _FILE_ATTRIBUTE_REPARSE_POINT)


def read_link(path):
    """Read a symlink or junction target without Win32 extended prefixes."""
    return strip_win_prefix(os.readlink(path))


def remove_link(path):
    """Remove a symlink or Windows junction without removing its target."""
    if not IS_WINDOWS:
        os.unlink(path)
        return
    try:
        os.unlink(path)
    except PermissionError:
        os.rmdir(path)


def create_symlink(target, link, is_dir=None):
    """Create a symlink, setting target_is_directory on Windows and clarifying privilege errors."""
    if not IS_WINDOWS:
        os.symlink(target, link)
        return
    if is_dir is None:
        is_dir = os.path.isdir(target)
    try:
        os.symlink(target, link, target_is_directory=bool(is_dir))
    except OSError as e:
        if getattr(e, "winerror", None) == 1314:
            raise OSError(
                e.errno,
                "cannot create symlink %s (enable Windows Developer Mode or run elevated)" % link,
            ) from e
        raise


def replace_symlink(target, link, is_dir=None):
    """Point link at target, replacing an existing symlink atomically where the OS allows."""
    tmp = "%s.%d.tmp" % (link, os.getpid())
    if os.path.lexists(tmp):
        remove_link(tmp)
    create_symlink(target, tmp, is_dir=is_dir)
    try:
        atomic_replace(tmp, link)
    except PermissionError:
        # Windows cannot replace an existing directory symlink in one MoveFileEx call.
        if IS_WINDOWS and is_link(link):
            remove_link(link)
            try:
                atomic_replace(tmp, link)
                return
            except OSError:
                remove_link(tmp)
                raise
        remove_link(tmp)
        raise
    except BaseException:
        if os.path.lexists(tmp):
            remove_link(tmp)
        raise


def atomic_replace(src, dst, retries=15):
    """Replace dst with src, retrying briefly on Windows sharing violations."""
    if not IS_WINDOWS:
        os.replace(src, dst)
        return
    for attempt in range(retries):
        try:
            os.replace(src, dst)
            return
        except PermissionError as e:
            if getattr(e, "winerror", None) not in (5, 32) or attempt == retries - 1:
                raise
            time.sleep(0.02 * (attempt + 1))


def write_text_lf(path, text, encoding="utf-8", errors="strict"):
    """Write text with LF endings regardless of platform."""
    with open(path, "w", encoding=encoding, errors=errors, newline="\n") as f:
        f.write(text)


def acquire_lock(path, timeout=30.0, poll=0.05):
    """Acquire an exclusive lock on path and return the open handle."""
    parent = os.path.dirname(path)
    if parent:
        os.makedirs(parent, exist_ok=True)
    # Non-truncating binary append avoids Windows sharing failures when another process holds the lock.
    fh = open(path, "a+b")
    deadline = time.time() + timeout
    if not IS_WINDOWS:
        while True:
            try:
                fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                return fh
            except OSError as e:
                if e.errno not in (errno.EAGAIN, errno.EWOULDBLOCK):
                    fh.close()
                    raise
                if time.time() > deadline:
                    fh.close()
                    raise TimeoutError("timed out waiting for %s" % short_path(path))
                time.sleep(poll)
    else:
        handle = msvcrt.get_osfhandle(fh.fileno())
        ov = _OVERLAPPED()
        flags = _LOCKFILE_EXCLUSIVE_LOCK | _LOCKFILE_FAIL_IMMEDIATELY
        while True:
            ok = _kernel32.LockFileEx(handle, flags, 0, 1, 0, ctypes.byref(ov))
            if ok:
                return fh
            err = ctypes.get_last_error()
            if err not in (_ERROR_LOCK_VIOLATION, _ERROR_IO_PENDING):
                fh.close()
                raise ctypes.WinError(err)
            if time.time() > deadline:
                fh.close()
                raise TimeoutError("timed out waiting for %s" % short_path(path))
            time.sleep(poll)


def release_lock(fh):
    """Release and close a handle returned by acquire_lock."""
    if fh is None:
        return
    try:
        if IS_WINDOWS:
            try:
                handle = msvcrt.get_osfhandle(fh.fileno())
                ov = _OVERLAPPED()
                _kernel32.UnlockFileEx(handle, 0, 1, 0, ctypes.byref(ov))
            except (OSError, ValueError):
                pass
    finally:
        try:
            fh.close()
        except OSError:
            pass


@contextlib.contextmanager
def file_lock(path, timeout=30.0, poll=0.05):
    fh = acquire_lock(path, timeout=timeout, poll=poll)
    try:
        yield fh
    finally:
        release_lock(fh)


def pid_alive(pid):
    """Return True if a process with pid is currently alive."""
    if pid <= 0:
        return False
    if not IS_WINDOWS:
        try:
            os.kill(pid, 0)
            return True
        except ProcessLookupError:
            return False
        except PermissionError:
            return True
    handle = _kernel32.OpenProcess(_PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
    if not handle:
        return ctypes.get_last_error() == _ERROR_ACCESS_DENIED
    try:
        code = wintypes.DWORD()
        if not _kernel32.GetExitCodeProcess(handle, ctypes.byref(code)):
            return False
        return code.value == _STILL_ACTIVE
    finally:
        _kernel32.CloseHandle(handle)


def popen_group_kwargs():
    """Subprocess kwargs that isolate a child so terminate_tree can kill its descendants."""
    if IS_WINDOWS:
        return {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP}
    return {"start_new_session": True}


def popen_detach_kwargs():
    """Subprocess kwargs that detach a background child from the caller's session."""
    if IS_WINDOWS:
        return {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP | subprocess.DETACHED_PROCESS}
    return {"start_new_session": True}


def terminate_tree(proc, grace=0.5):
    """Terminate proc and its descendants cleanly, escalating to a hard kill after grace seconds."""
    if proc.poll() is not None:
        return
    if not IS_WINDOWS:
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try:
                os.killpg(proc.pid, sig)
            except OSError:
                try:
                    proc.terminate() if sig == signal.SIGTERM else proc.kill()
                except OSError:
                    pass
            try:
                proc.wait(timeout=grace)
                return
            except subprocess.TimeoutExpired:
                pass
        return
    try:
        subprocess.run(
            ["taskkill", "/T", "/F", "/PID", str(proc.pid)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=max(grace * 4, 2.0),
        )
    except (OSError, subprocess.SubprocessError):
        try:
            proc.kill()
        except OSError:
            pass
    try:
        proc.wait(timeout=grace)
    except subprocess.TimeoutExpired:
        pass


def host_name():
    """Return the local host name without trailing whitespace or CR."""
    return socket.gethostname().strip()


def script_cmd(path, *args):
    """Build argv for invoking a z-agent script, keeping non-Python test stubs runnable on POSIX."""
    if IS_WINDOWS:
        return [sys.executable, path] + list(args)
    try:
        with open(path, "rb") as f:
            first = f.readline(128)
        if b"python" in first:
            return [sys.executable, path] + list(args)
    except OSError:
        pass
    return [path] + list(args)
