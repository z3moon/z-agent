#!/usr/bin/env python3
"""Parse and lint `## ★ Impact:` entries in history files.

Shared by ctx-impact, ctx-status, ctx-archive, and _ctx_decisions.py so every
tool uses the same colon-required heading grammar and field checks.

Usage
  _ctx_impact.py check <ctx_dir> <today YYYY-MM-DD>
"""
import datetime
import os
import re
import sys

HEAD = re.compile(r"## ★ (?:(?i:impact)|성과)\s*:\s*(.*)$")
HEAD_NO_COLON = re.compile(r"## ★ (?:(?i:impact)|성과)(?:\s|$)")
FIELD = re.compile(r"[-*]\s+(?:\*\*([^*:]+)\*\*\s*:|\*\*([^*:]+):\*\*|([^:]+):)\s*(.*)")
SECTION_END = re.compile(r"#{1,2}(?:\s|$)")
FENCE_TICK = re.compile(r" {0,3}(`{3,})[^`]*$")
FENCE_TILDE = re.compile(r" {0,3}(~{3,})")
DATE_RE = re.compile(r"\d{4}-\d{2}-\d{2}$")
DATE_FILE = re.compile(r"\d{4}-\d{2}-\d{2}-.*\.md$")
KR_TOKEN = re.compile(r"^(?:(?:KR|O|G|KPI)\d+|hygiene)$")
MEASURED_EN = re.compile(r"(?i)measured(?=$|[\s—–:-])")
ESTIMATED_EN = re.compile(r"(?i)estimated(?=$|[\s—–:-])")

FIELDS = {
    "kr": "kr",
    "change": "change", "변화": "change",
    "evidence": "evidence", "증거": "evidence",
    "rp": "rp",
    "beneficiary": "who", "수혜자·증언": "who",
    "date": "date", "날짜": "date",
}
_KIND_RANK = {"unknown": 0, "estimated": 1, "measured": 2}


def parse_date(text):
    if DATE_RE.match(text):
        try:
            return datetime.date.fromisoformat(text)
        except ValueError:
            pass
    return None


def _strip_comments(line, in_comment):
    out = []
    i, n = 0, len(line)
    while i < n:
        if in_comment:
            end = line.find("-->", i)
            if end < 0:
                return "".join(out), True
            in_comment = False
            i = end + 3
            continue
        if line[i] == "`":
            # Skip inline code spans so mentions like `<!--` do not open comments.
            j = i
            while j < n and line[j] == "`":
                j += 1
            ticks = line[i:j]
            close = line.find(ticks, j)
            if close >= 0:
                out.append(line[i:close + len(ticks)])
                i = close + len(ticks)
            else:
                out.append(ticks)
                i = j
        elif line.startswith("<!--", i):
            in_comment = True
            i += 4
        else:
            out.append(line[i])
            i += 1
    return "".join(out), in_comment


def iter_lines(lines, start=1):
    """Yield (line_no, text) outside backtick/tilde fences and HTML comments."""
    fence = None
    in_comment = False
    for no, raw in enumerate(lines, start):
        line = raw.rstrip("\r\n")
        if fence is not None:
            ch, length = fence
            stripped = line.lstrip(" ")
            indent = len(line) - len(stripped)
            if indent <= 3 and stripped.startswith(ch * length) and not stripped.lstrip(ch).strip(" \t"):
                fence = None
            continue
        if in_comment:
            line, in_comment = _strip_comments(line, True)
            if not line:
                continue
            if not in_comment:
                m = FENCE_TICK.match(line) or FENCE_TILDE.match(line)
                if m:
                    tok = m.group(1)
                    fence = (tok[0], len(tok))
                    continue
            yield no, line
            continue
        m = FENCE_TICK.match(line) or FENCE_TILDE.match(line)
        if m:
            tok = m.group(1)
            fence = (tok[0], len(tok))
            continue
        line, in_comment = _strip_comments(line, False)
        yield no, line


def handoff_status(ctx_dir):
    hp = os.path.join(ctx_dir, "HANDOFF.md")
    if not os.path.isfile(hp):
        return ""
    with open(hp, encoding="utf-8-sig", errors="replace") as f:
        lines = f.read().splitlines()
    if not lines or lines[0].strip() != "---":
        return ""
    for line in lines[1:]:
        if line.strip() == "---":
            break
        if line.lower().startswith("status:"):
            val = line.split(":", 1)[1].strip()
            val = re.sub(r"(?:^|\s)#.*$", "", val).strip().strip("\"'")
            return val.lower()
    return ""


def split_ids(text):
    return [x.strip() for x in text.split(",") if x.strip()]


def classify_change(change):
    if not change:
        return "unknown"
    if change.startswith("실측") or MEASURED_EN.match(change):
        return "measured"
    if change.startswith("추정") or ESTIMATED_EN.match(change):
        return "estimated"
    return "unknown"


def scan_file(path, branch=""):
    name = os.path.basename(path)
    default_date = name[:10]
    entries, no_colons = [], []
    cur = None
    with open(path, encoding="utf-8-sig", errors="replace") as f:
        for no, line in iter_lines(f):
            hm = HEAD.match(line)
            if hm:
                cur = {
                    "file": name, "line": no, "date": default_date, "date_raw": "",
                    "branch": branch, "title": hm.group(1).strip(),
                    "kr": [], "rp": [], "change": "", "evidence": "", "who": "",
                }
                entries.append(cur)
            elif HEAD_NO_COLON.match(line):
                cur = None
                no_colons.append({"file": name, "line": no, "date": default_date, "branch": branch})
            elif SECTION_END.match(line):
                cur = None
            elif cur is not None:
                if line.startswith("#"):
                    continue
                m = FIELD.match(line.strip())
                if m:
                    label = (m.group(1) or m.group(2) or m.group(3)).strip().lower()
                    key = FIELDS.get(label)
                    if key:
                        val = m.group(4).strip()
                        if key in ("kr", "rp"):
                            cur[key] = split_ids(val)
                        elif key == "date":
                            cur["date_raw"] = val
                            if parse_date(val) is not None:
                                cur["date"] = val
                        else:
                            cur[key] = val
    return entries, no_colons


def scan_dir(histdir, dated_only=False):
    entries, no_colons = [], []
    if not os.path.isdir(histdir):
        return entries, no_colons
    for name in sorted(os.listdir(histdir)):
        if dated_only:
            if not DATE_FILE.match(name):
                continue
        elif not name.endswith(".md"):
            continue
        path = os.path.join(histdir, name)
        if not os.path.isfile(path):
            continue
        e, nc = scan_file(path)
        entries.extend(e)
        no_colons.extend(nc)
    return entries, no_colons


def dedupe(entries):
    """Deduplicate by (branch, lowercase title), keeping measured over estimated."""
    kept = []
    by_key = {}
    dups = []
    for e in entries:
        norm = e["title"].strip().lower()
        if not norm:
            kept.append(e)
            continue
        key = (e["branch"], norm)
        if key not in by_key:
            by_key[key] = (len(kept), e)
            kept.append(e)
            continue
        idx, first = by_key[key]
        dups.append((e, first))
        cur = kept[idx]
        cur_score = (_KIND_RANK[classify_change(cur["change"])], cur["date"])
        new_score = (_KIND_RANK[classify_change(e["change"])], e["date"])
        if new_score >= cur_score:
            kept[idx] = e
    return kept, dups


def _loc(item, prefix):
    return "%s%s:%d" % (prefix, item["file"], item["line"])


def lint_entry(entry, prefix="history/"):
    at = _loc(entry, prefix)
    issues = []
    if not entry["kr"]:
        issues.append("%s impact missing KR field" % at)
    else:
        bad = [t for t in entry["kr"] if not KR_TOKEN.match(t)]
        if bad:
            issues.append(
                "%s impact invalid KR token(s) %s (expected KR/O/G/KPI + digits or hygiene)"
                % (at, ", ".join(bad))
            )
    if not entry["change"]:
        issues.append("%s impact missing Change field" % at)
    elif classify_change(entry["change"]) == "unknown":
        issues.append(
            "%s impact Change must start with Measured or Estimated (got %s)"
            % (at, entry["change"])
        )
    if not entry["evidence"]:
        issues.append("%s impact missing Evidence field" % at)
    if entry.get("date_raw") and parse_date(entry["date_raw"]) is None:
        issues.append("%s impact invalid Date %s (expected YYYY-MM-DD)" % (at, entry["date_raw"]))
    return issues


def lint_no_colon(item, prefix="history/"):
    return "%s impact heading is missing a colon" % _loc(item, prefix)


def lint_duplicate(dup, first, prefix="history/"):
    return "%s duplicate impact title %r (already in %s)" % (
        _loc(dup, prefix), dup["title"], _loc(first, prefix)
    )


def lint_dir(histdir, since="", dated_only=True):
    entries, no_colons = scan_dir(histdir, dated_only=dated_only)
    _, dups = dedupe(entries)
    issues = []
    for nc in no_colons:
        if since and nc["file"][:10] < since:
            continue
        issues.append((nc["file"], nc["line"], lint_no_colon(nc)))
    for e in entries:
        if since and e["file"][:10] < since:
            continue
        for msg in lint_entry(e):
            issues.append((e["file"], e["line"], msg))
    for dup, first in dups:
        if since and dup["file"][:10] < since:
            continue
        issues.append((dup["file"], dup["line"], lint_duplicate(dup, first)))
    issues.sort(key=lambda x: (x[0], x[1]))
    return [msg for _, _, msg in issues]


def _is_past(filename, today):
    return bool(today and DATE_FILE.match(filename) and filename[:10] < today)


def check_archive(ctx_dir, today):
    histdir = os.path.join(ctx_dir, "history")
    entries, no_colons = scan_dir(histdir, dated_only=False)
    if not entries:
        sys.stderr.write(
            "ctx: missing ★ Impact entry. Record it in %s and run ctx-save, then retry.\n"
            "  If there is no impact to record, confirm with the user and pass --no-impact.\n"
            % histdir
        )
        for nc in no_colons:
            sys.stderr.write("  " + lint_no_colon(nc) + "\n")
        return 1
    entry_issues = [(e, lint_entry(e)) for e in entries]
    valid_count = sum(1 for _, iss in entry_issues if not iss)
    _, dups = dedupe(entries)
    blocking, warnings = [], []
    # Past history files are immutable (P3), so only warn on them when another valid entry exists.
    for nc in no_colons:
        msg = lint_no_colon(nc)
        if valid_count == 0 or not _is_past(nc["file"], today):
            blocking.append((nc["file"], nc["line"], msg))
        else:
            warnings.append((nc["file"], nc["line"], msg))
    for e, iss in entry_issues:
        for msg in iss:
            if valid_count == 0 or not _is_past(e["file"], today):
                blocking.append((e["file"], e["line"], msg))
            else:
                warnings.append((e["file"], e["line"], msg))
    for dup, first in dups:
        msg = lint_duplicate(dup, first)
        if valid_count == 0 or not _is_past(dup["file"], today):
            blocking.append((dup["file"], dup["line"], msg))
        else:
            warnings.append((dup["file"], dup["line"], msg))
    blocking.sort(key=lambda x: (x[0], x[1]))
    warnings.sort(key=lambda x: (x[0], x[1]))
    if blocking:
        sys.stderr.write(
            "ctx: ★ Impact entry has lint issue(s). Fix it in %s and run ctx-save, then retry.\n"
            "  If there is no impact to record, confirm with the user and pass --no-impact.\n"
            % histdir
        )
        for _, _, msg in blocking:
            sys.stderr.write("  " + msg + "\n")
        return 1
    for _, _, msg in warnings:
        sys.stderr.write("ctx-archive: warning: %s\n" % msg)
    return 0


def main():
    sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
    import _ctx_compat
    _ctx_compat.ensure_utf8_stdio()
    args = sys.argv[1:]
    if len(args) != 3 or args[0] != "check":
        sys.exit(__doc__.strip())
    sys.exit(check_archive(args[1], args[2]))


if __name__ == "__main__":
    main()
