"""Locked, atomic HANDOFF.md edits, shared frontmatter sessions parsing, and the Current Status summary.

Writers hold <data>/.git/ctx-handoff.lock from the first read to the last replace, so parallel
session starts and saves never drop each other's edits.

Test hook. CTX_HANDOFF_BARRIER=<n>:<dir> records each lock() call in <dir> and holds every write,
after its temp file is written and before the rename, until n runs have called lock(). Without the
lock, all runs would then write from the same copy.
"""
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402

_held = []
_SESSION_ITEM = re.compile(r"\s*- ")


def read_raw(path):
    """Read path preserving line endings and non-UTF-8 bytes, splitting any leading UTF-8 BOM."""
    with open(path, encoding="utf-8", errors="surrogateescape", newline="") as f:
        raw = f.read()
    if raw.startswith("\ufeff"):
        return "\ufeff", raw[1:]
    return "", raw


def clean_session(val):
    return val.split("#", 1)[0].strip().strip("'\"")


def parse_sessions(fm_lines):
    """Parse sessions from frontmatter lines without fences.

    Returns (key_idx, items, row_idxs, inline) with 0-based indices into fm_lines.
    """
    key = next((i for i, line in enumerate(fm_lines) if line.startswith("sessions:")), None)
    items, rows, inline = [], [], ""
    if key is None:
        return key, items, rows, inline
    inline = fm_lines[key].split(":", 1)[1].split("#", 1)[0].strip()
    if inline:
        items = [clean_session(x) for x in inline.strip("[]").split(",") if clean_session(x)]
    else:
        for i in range(key + 1, len(fm_lines)):
            line = fm_lines[i]
            if _SESSION_ITEM.match(line):
                val = clean_session(line.split("-", 1)[1])
                if val:
                    items.append(val)
                rows.append(i)
            elif line and not line[0].isspace() and not line.startswith("#"):
                break
    return key, items, rows, inline


def lock(data):
    """Take the lock for the rest of this process. The kernel releases it if the process dies."""
    barrier = os.environ.get("CTX_HANDOFF_BARRIER")
    if barrier:
        open(os.path.join(barrier.split(":", 1)[1], str(os.getpid())), "w", encoding="utf-8").close()
    git = os.path.join(data, ".git")
    if not os.path.isdir(git):
        sys.exit("ctx: %s is not a git repo." % data)
    lp = os.path.join(git, "ctx-handoff.lock")
    try:
        fh = _ctx_compat.acquire_lock(lp, timeout=30.0, poll=0.01)
    except TimeoutError:
        sys.exit("ctx: another session has held %s for over 30s.\n"
                 "  Retry shortly, and report to the user if it persists." % lp)
    # Closing the file would release the lock.
    _held.append(fh)


def unlock():
    while _held:
        _ctx_compat.release_lock(_held.pop())


def write(path, text):
    """Replace path through a temp file so readers never see a partial file. Call lock() first."""
    d, base = os.path.split(path)
    # Temp files exist only while their writer holds the lock, so one found now is from a killed run.
    for name in os.listdir(d or "."):
        if name.startswith(base + ".") and name.endswith(".tmp") and name[len(base) + 1:-4].isdigit():
            try:
                os.unlink(os.path.join(d, name))
            except OSError:
                pass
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
        _ctx_compat.atomic_replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def first_sentence(body):
    """Return the first sentence of the Current Status section from HANDOFF body lines, at most 100 chars."""
    text, inside = [], False
    for line in body:
        if line.startswith("## "):
            if inside:
                break
            heading = line[3:].strip()
            inside = heading.lower() == "current status" or heading == "현재 상태"
        elif inside:
            text.append(line)
    para = []
    for line in re.sub(r"<!--.*?-->", "", "\n".join(text), flags=re.S).split("\n"):
        if line.strip():
            para.append(line.strip())
        elif para:
            break
    s = re.sub(r"\s+", " ", " ".join(para))
    m = re.match(r"(.+?[.!?])(?=\s|$)", s)
    s = m.group(1) if m else s
    return (s if len(s) <= 100 else s[:99] + "…") or "(no current status)"
