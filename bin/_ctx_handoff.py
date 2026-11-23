"""Locked, atomic HANDOFF.md edits shared by ctx-session and ctx_fm_set.

Writers hold <data>/.git/ctx-handoff.lock from the first read to the last replace, so parallel
session starts and saves never drop each other's edits.

Test hook. CTX_HANDOFF_BARRIER=<n>:<dir> records each lock() call in <dir> and holds every write,
after its temp file is written and before the rename, until n runs have called lock(). Without the
lock, all runs would then write from the same copy.
"""
import fcntl
import os
import sys
import time

_held = []


def lock(data):
    """Take the lock for the rest of this process. The kernel releases it if the process dies."""
    barrier = os.environ.get("CTX_HANDOFF_BARRIER")
    if barrier:
        open(os.path.join(barrier.split(":", 1)[1], str(os.getpid())), "w").close()
    git = os.path.join(data, ".git")
    if not os.path.isdir(git):
        sys.exit("ctx: %s is not a git repo." % data)
    f = open(os.path.join(git, "ctx-handoff.lock"), "w")
    deadline = time.time() + 30
    while True:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.time() > deadline:
                sys.exit("ctx: another session has held %s for over 30s.\n"
                         "  Retry shortly, and report to the user if it persists." % f.name)
            time.sleep(0.01)
    # Closing the file would release the lock.
    _held.append(f)


def write(path, text):
    """Replace path through a temp file so readers never see a partial file. Call lock() first."""
    d, base = os.path.split(path)
    # Temp files exist only while their writer holds the lock, so one found now is from a killed run.
    for name in os.listdir(d or "."):
        if name.startswith(base + ".") and name.endswith(".tmp") and name[len(base) + 1:-4].isdigit():
            os.unlink(os.path.join(d, name))
    # The pid keeps the name unique among live writers without tempfile's import cost.
    tmp = "%s.%d.tmp" % (path, os.getpid())
    # Keep caller line endings and any non-UTF-8 bytes unchanged.
    f = open(tmp, "w", encoding="utf-8", errors="surrogateescape", newline="")
    try:
        with f:
            f.write(text)
        barrier = os.environ.get("CTX_HANDOFF_BARRIER")
        if barrier:
            n, bd = barrier.split(":", 1)
            for _ in range(600):
                if len(os.listdir(bd)) >= int(n):
                    break
                time.sleep(0.05)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
