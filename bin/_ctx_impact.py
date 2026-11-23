#!/usr/bin/env python3
"""Parse and lint `## ★ Impact:` entries in history files.

Shared by ctx-impact, ctx-status, ctx-archive, and _ctx_decisions.py so every
tool uses the same colon-required heading grammar and field checks.

Usage
  _ctx_impact.py check <ctx_dir> <today YYYY-MM-DD>
"""
import os
import re
import sys

HEAD = re.compile(r"## ★ (?:(?i:impact)|성과)\s*:\s*(.*)$")
HEAD_NO_COLON = re.compile(r"## ★ (?:(?i:impact)|성과)(?:\s|$)")
FIELD = re.compile(r"- ([^:]+):\s*(.*)")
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


def split_ids(text):
    return [x for x in re.split(r"[\s,]+", text) if x]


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
    cur, fenced = None, False
    with open(path, encoding="utf-8", errors="replace") as f:
        for no, raw in enumerate(f, 1):
            line = raw.rstrip("\r\n")
            if line.startswith("```"):
                fenced = not fenced
                continue
            if fenced:
                continue
            hm = HEAD.match(line)
            if hm:
                cur = {
                    "file": name, "line": no, "date": default_date, "branch": branch,
                    "title": hm.group(1).strip(),
                    "kr": [], "rp": [], "change": "", "evidence": "", "who": "",
                }
                entries.append(cur)
            elif HEAD_NO_COLON.match(line):
                cur = None
                no_colons.append({"file": name, "line": no, "date": default_date, "branch": branch})
            elif line.startswith("#"):
                cur = None
            elif cur is not None:
                m = FIELD.match(line.strip())
                if m:
                    key = FIELDS.get(m.group(1).strip().lower())
                    if key:
                        val = m.group(2).strip()
                        cur[key] = split_ids(val) if key in ("kr", "rp") else val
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
    return issues


def lint_no_colon(item, prefix="history/"):
    return "%s impact heading is missing a colon" % _loc(item, prefix)


def lint_dir(histdir, since="", dated_only=True):
    entries, no_colons = scan_dir(histdir, dated_only=dated_only)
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
    args = sys.argv[1:]
    if len(args) != 3 or args[0] != "check":
        sys.exit(__doc__.strip())
    sys.exit(check_archive(args[1], args[2]))


if __name__ == "__main__":
    main()
