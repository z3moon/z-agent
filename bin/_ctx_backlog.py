#!/usr/bin/env python3
"""Read workspace backlog item files (B<n>-<slug>.md) for ctx-backlog and ctx-status.

Usage
  _ctx_backlog.py list <ws_dir> <ws_name>   Counts, next ID, sorted items, and checks for one workspace.
  _ctx_backlog.py all  <ws_root>            Every workspace with backlog items or warnings.
  _ctx_backlog.py find <ws_dir> B<n>        Print workspace-relative paths of files numbered n.

Items live in <ws>/_backlog/ (open or hold), directly inside a context directory (taken), or in
<ws>/_archive/<name>/ (archived with their context, or dropped into _archive/_dropped/). Numbers are
never reused, so the next ID counts all three locations. Content checks cover _backlog/ and context
directories only, because archived files change only through ctx-save --archived.
"""
import datetime
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _ctx_strategy import _frontmatter  # noqa: E402

BACKLOG = "_backlog"
ARCHIVE = "_archive"
NOT_CONTEXTS = (BACKLOG, ARCHIVE, "_lessons")
REQUIRED = ("id", "status", "priority", "goal", "checked")
STATUSES = ("open", "hold")
PRIORITIES = ("P0", "P1", "P2")

ITEM_NAME = re.compile(r"B(\d+)-.+\.md$")
_ID = re.compile(r"B(\d+)$")
_DATE = re.compile(r"\d{4}-\d{2}-\d{2}$")
_FENCE = re.compile(r"\s*(```|~~~)")
_MD_LINK = re.compile(r"\[[^\]]*\]\(\s*<?([^)\s>]+)[^)]*\)")
_REF_DEF = re.compile(r"\s*\[[^\]]+\]:\s*<?([^\s>]+)")
_SCHEME = re.compile(r"[A-Za-z][A-Za-z0-9+.-]*:")
_BUG = re.compile(r"b/\d+")
# The lookbehinds keep URL path segments such as https://host/home/x from matching.
_BARE = (
    ("file:// link", re.compile(r"file://[^\s)\]>`'\"]*")),
    ("machine-local path", re.compile(r"(?<![\w.~/-])/(?:usr/local/google/home|home|Users)/[^\s)\]>`'\"]+")),
    ("relative path", re.compile(r"(?<![\w.~/-])\.\.?/[^\s)\]>`'\"]+")),
)
_LOCAL = re.compile(r"/(?:usr/local/google/home|home|Users)/")


class Item(object):
    def __init__(self, path, rel):
        self.path = path
        self.rel = rel
        self.name = os.path.basename(path)
        m = ITEM_NAME.match(self.name)
        self.num = int(m.group(1)) if m else None
        self.fm = None
        self.title = ""
        self.body = []  # (line number, text)
        with open(path, encoding="utf-8-sig", errors="replace") as f:
            lines = f.read().splitlines()
        start = 0
        if lines and lines[0].strip() == "---":
            for i in range(1, len(lines)):
                if lines[i].strip() == "---":
                    self.fm = _frontmatter(lines[1:i])
                    start = i + 1
                    break
        self.body = [(n + 1, lines[n]) for n in range(start, len(lines))]
        for _, line in self.body:
            if line.startswith("# "):
                self.title = line[2:].strip()
                break

    def get(self, key):
        v = (self.fm or {}).get(key, "")
        return ", ".join(v) if isinstance(v, list) else v


def _md_files(d):
    try:
        names = sorted(os.listdir(d))
    except OSError:
        return []
    return [n for n in names if n.endswith(".md") and os.path.isfile(os.path.join(d, n))]


def context_dirs(ws_dir):
    """Context directory names directly inside a workspace (worktrees and topics)."""
    try:
        names = sorted(os.listdir(ws_dir))
    except OSError:
        return []
    return [n for n in names if n not in NOT_CONTEXTS and not n.startswith(".")
            and os.path.isdir(os.path.join(ws_dir, n))]


def items_in(d, rel_prefix=""):
    """Item files directly inside one directory (_backlog/ or a context directory)."""
    return [Item(os.path.join(d, n), rel_prefix + n) for n in _md_files(d) if ITEM_NAME.match(n)]


def load_backlog(ws_dir):
    return items_in(os.path.join(ws_dir, BACKLOG), BACKLOG + "/")


def numbered_files(ws_dir):
    """Map item number to workspace-relative paths across _backlog/, contexts, and _archive/."""
    dirs = [BACKLOG] + context_dirs(ws_dir)
    arch = os.path.join(ws_dir, ARCHIVE)
    if os.path.isdir(arch):
        dirs += [ARCHIVE + "/" + n for n in sorted(os.listdir(arch)) if os.path.isdir(os.path.join(arch, n))]
    nums = {}
    for d in dirs:
        for n in _md_files(os.path.join(ws_dir, d)):
            m = ITEM_NAME.match(n)
            if m:
                nums.setdefault(int(m.group(1)), []).append(d + "/" + n)
    return nums


def next_id(ws_dir, nums=None):
    nums = numbered_files(ws_dir) if nums is None else nums
    return max(nums) + 1 if nums else 1


def _valid_date(v):
    if not _DATE.match(v):
        return False
    try:
        datetime.datetime.strptime(v, "%Y-%m-%d")
        return True
    except ValueError:
        return False


def _link_kind(target):
    if target.startswith("#") or _BUG.match(target):
        return None
    if target.lower().startswith("file:"):
        return "file:// link"
    if _SCHEME.match(target):
        return None
    if _LOCAL.match(target):
        return "machine-local path"
    return "relative path"


def link_problems(item):
    """Forbidden links outside fenced code blocks and HTML comments, as (line, kind, target)."""
    out, fence, comment = [], None, False
    for n, line in item.body:
        m = _FENCE.match(line)
        if fence:
            if m and m.group(1) == fence:
                fence = None
            continue
        if m and not comment:
            fence = m.group(1)
            continue
        text, kept = line, ""
        while text:
            if comment:
                end = text.find("-->")
                if end < 0:
                    text = ""
                    break
                comment, text = False, text[end + 3:]
            else:
                start = text.find("<!--")
                if start < 0:
                    kept, text = kept + text, ""
                    break
                kept, comment, text = kept + text[:start], True, text[start + 4:]
        for rx in (_MD_LINK, _REF_DEF):
            for lm in rx.finditer(kept):
                kind = _link_kind(lm.group(1))
                if kind:
                    out.append((n, kind, lm.group(1)))
        # Blank out link targets so the bare scan does not report them twice.
        bare = _REF_DEF.sub(" ", _MD_LINK.sub(" ", kept))
        for kind, rx in _BARE:
            for bm in rx.finditer(bare):
                out.append((n, kind, bm.group(0)))
    return sorted(out, key=lambda p: p[0])


def check_item(item):
    """Warnings for one item file, each prefixed with its workspace-relative path."""
    w = []
    if item.fm is None:
        w.append("missing frontmatter")
    else:
        for key in REQUIRED:
            if not item.get(key):
                w.append("missing " + key)
        iid, status, prio, checked = (item.get(k) for k in ("id", "status", "priority", "checked"))
        if iid:
            m = _ID.match(iid)
            if not m:
                w.append("invalid id: " + iid)
            elif item.num is not None and int(m.group(1)) != item.num:
                w.append("id %s does not match file name B%d" % (iid, item.num))
        if status and status not in STATUSES:
            w.append("invalid status: " + status)
        if prio and prio not in PRIORITIES:
            w.append("invalid priority: " + prio)
        if checked and not _valid_date(checked):
            w.append("invalid checked: " + checked)
    if not item.title:
        w.append("missing H1 title")
    out = ["%s: %s" % (item.rel, x) for x in w]
    out += ["%s:%d: forbidden link (%s): %s" % (item.rel, n, kind, t) for n, kind, t in link_problems(item)]
    return out


def checks(ws_dir, nums=None):
    """Warnings for item contents in _backlog/ and contexts, stray names, and duplicate numbers."""
    nums = numbered_files(ws_dir) if nums is None else nums
    out = []
    for n in _md_files(os.path.join(ws_dir, BACKLOG)):
        if not ITEM_NAME.match(n):
            out.append("%s/%s: not an item file name (B<n>-<slug>.md)" % (BACKLOG, n))
    items = load_backlog(ws_dir)
    for d in context_dirs(ws_dir):
        items += items_in(os.path.join(ws_dir, d), d + "/")
    for item in items:
        out += check_item(item)
    for num in sorted(nums):
        if len(nums[num]) > 1:
            out.append("B%d is used more than once: %s" % (num, ", ".join(sorted(nums[num]))))
    return out


def summary(items):
    """One-line counts such as '3 open, 1 hold (P0 1)'."""
    status = [i.get("status") for i in items]
    p0 = sum(1 for i in items if i.get("priority") == "P0")
    s = "%d open, %d hold" % (status.count("open"), status.count("hold"))
    return s + (" (P0 %d)" % p0 if p0 else "")


def _sort_key(item):
    prio = item.get("priority")
    return (PRIORITIES.index(prio) if prio in PRIORITIES else len(PRIORITIES), item.num)


def render(ws_dir, ws_name, empty_note=True):
    nums = numbered_files(ws_dir)
    items = sorted(load_backlog(ws_dir), key=_sort_key)
    warns = checks(ws_dir, nums)
    lines = ["--- Backlog (%s) ---" % ws_name, "%s · next B%d" % (summary(items), next_id(ws_dir, nums))]
    rows = [(i.get("priority") or "?", "B%d" % i.num, i.get("status") or "?", i.get("goal") or "?",
             i.get("checked") or "?", i.title or "(no title)") for i in items]
    widths = [max(len(r[c]) for r in rows) for c in range(5)] if rows else []
    for r in rows:
        lines.append("  " + "  ".join(r[c].ljust(widths[c]) for c in range(5)) + "  " + r[5])
    if not rows and empty_note:
        lines.append("  (no items in %s)" % os.path.join(ws_dir, BACKLOG))
    if warns:
        lines.append("--- Checks (%d) ---" % len(warns))
        lines += ["  " + w for w in warns]
    return "\n".join(lines), bool(rows or warns)


def find(ws_dir, ident):
    m = _ID.match(ident)
    nums = numbered_files(ws_dir)
    return nums.get(int(m.group(1)), []) if m else []


def main(argv):
    if len(argv) == 3 and argv[0] == "list":
        print(render(argv[1], argv[2])[0])
        return 0
    if len(argv) == 2 and argv[0] == "all":
        root, shown = argv[1], 0
        for ws in sorted(os.listdir(root)) if os.path.isdir(root) else []:
            d = os.path.join(root, ws)
            # Skip symlinked workspace names so one workspace is not listed twice.
            if os.path.islink(d) or not os.path.isdir(d) or ws.startswith("."):
                continue
            text, has = render(d, ws, empty_note=False)
            if has:
                print(text)
                shown += 1
        if not shown:
            print("(no backlog items under %s)" % root)
        return 0
    if len(argv) == 3 and argv[0] == "find":
        for p in find(argv[1], argv[2]):
            print(p)
        return 0
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
