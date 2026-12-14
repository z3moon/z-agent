#!/usr/bin/env python3
"""Count and validate `## ✓ Decision:` entries in history and Confirmed Decisions in HANDOFF.

Usage
  _ctx_decisions.py report  <ctx_dir> <today YYYY-MM-DD> <name>
  _ctx_decisions.py summary <ctx_dir> <today YYYY-MM-DD>
  _ctx_decisions.py warn    <ctx_dir> <today YYYY-MM-DD>

  report   Print counts, next ID, and any issues. Exits 1 when issues are found.
  summary  Print a one-line summary for ctx-status and the issue count on line 2.
  warn     Called by ctx-save after commit. Prints issues when present, always exits 0.

Decisions starting with D<n> use the structured format with five required fields.
Legacy entries without an ID treat missing fields as unknown. Because history is
immutable (P3), only today's history files are checked; IDs are required on files
dated after ID_REQUIRED_AFTER. HANDOFF is rewritten in place, so it is always checked.
"""
import os
import re
import sys
from urllib.parse import unquote

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402
import _ctx_impact  # noqa: E402

REQUIRED = ("decider", "context", "rationale", "alternatives", "cost")
FIELD_LABEL = {
    "decider": "Decider",
    "context": "Context",
    "rationale": "Rationale",
    "alternatives": "Alternatives",
    "cost": "Cost",
    "supersedes": "Supersedes",
}
FIELD_MAP = {
    "decider": "decider", "결정자": "decider",
    "context": "context", "맥락": "context",
    "rationale": "rationale", "근거": "rationale",
    "alternatives": "alternatives", "대안": "alternatives",
    "cost": "cost", "비용": "cost",
    "supersedes": "supersedes", "대체": "supersedes",
}
# Rollout day files mix legacy and structured entries, so IDs are only enforced after this date.
ID_REQUIRED_AFTER = "2026-11-20"
# Match approval values before agent because both start with agent.
DECIDERS = (
    ("approve", re.compile(r"agent\s+proposed(?:\s*[,;/]\s*|\s+and\s+)user\s+approved(?=$|\s*[(—–\-:,;/])", re.I)),
    ("approve", re.compile(r"에이전트\s*제안(?:\s*[,;/·]\s*|\s*후\s*|\s+)사용자\s*승인(?=$|\s*[(—–\-:,;/])")),
    ("user", re.compile(r"user(?=$|\s*[(—–\-:,;/])", re.I)),
    ("user", re.compile(r"사용자(?=$|\s*[(—–\-:,;/])")),
    ("agent", re.compile(r"agent(?=$|\s*[(—–\-:,;/])", re.I)),
    ("agent", re.compile(r"에이전트(?=$|\s*[(—–\-:,;/])")),
)
_FLABEL = r"(?:(?i:decider|context|rationale|alternatives|cost|supersedes)|결정자|맥락|근거|대안|비용|대체)"
FIELD = re.compile(r"[-*]\s+(?:\*\*(%s)\*\*\s*:|\*\*(%s):\*\*|(%s)\s*:)\s*(.*)$" % (_FLABEL, _FLABEL, _FLABEL))
# Legacy entries allow modifiers before the colon, like `## ✓ Decision (revised):`. Only direct colons carry IDs.
TITLE = re.compile(r"## ✓ (?:(?i:decision)|결정)(?=[:\s]|$)(:?)\s*(.*)$")
ID = re.compile(r"(?:\*\*D(\d+):?\*\*|D(\d+))(?=[\s:]|$)")
REF = re.compile(r"\bD\d+\b")
# Check only a leading ID so inline mentions like `(D6)` do not count as the item's own ID.
ITEM_ID = re.compile(r"[-*]\s+(?:\*\*(D\d+):?\*\*|(D\d+))(?=[\s:]|$)")
LINK = re.compile(r"\[[^\]]*\]\(([^)]*)\)")
SCHEME = re.compile(r"[A-Za-z][A-Za-z0-9+.-]*:")


def decider(value):
    v = value.strip()
    for bucket, pat in DECIDERS:
        if pat.match(v):
            return bucket
    return None


def links(line):
    return LINK.findall(re.sub(r"`[^`]*`", "", line))


def resolve(target, base):
    t = target.strip()
    t = t[1:-1] if t.startswith("<") and t.endswith(">") else (t.split() or [""])[0]
    path = unquote(t.split("#", 1)[0])
    # Skip absolute paths and URLs because they vary by machine or are external.
    if not path or SCHEME.match(t) or t.startswith("/") or t.startswith("\\\\"):
        return None
    return os.path.normpath(os.path.join(base, path))


def scan(histdir):
    out = []
    if not os.path.isdir(histdir):
        return out
    for name in sorted(os.listdir(histdir)):
        if not re.match(r"\d{4}-\d{2}-\d{2}-.*\.md$", name):
            continue
        with open(os.path.join(histdir, name), encoding="utf-8-sig", errors="replace") as f:
            lines = f.read().splitlines()
        cur, field = None, None
        for no, line in _ctx_impact.iter_lines(lines):
            m = TITLE.match(line)
            if m:
                idm = ID.match(m.group(2)) if m.group(1) else None
                did = (idm.group(1) or idm.group(2)) if idm else ""
                cur = {"file": name, "line": no, "id": "D" + did if did else "", "fields": {}, "links": []}
                out.append(cur)
                field = None
            elif _ctx_impact.SECTION_END.match(line):
                cur, field = None, None
            elif cur is not None:
                cur["links"] += links(line)
                if line.startswith("#"):
                    field = None
                    continue
                f = FIELD.match(line)
                if f:
                    field = FIELD_MAP[(f.group(1) or f.group(2) or f.group(3)).lower()]
                    cur["fields"][field] = cur["fields"].get(field) or f.group(4).strip()
                elif field and line[:1].isspace() and line.strip():
                    cur["fields"][field] = cur["fields"][field] or line.strip()
                elif line.strip():
                    field = None
    return out


def handoff(ctx_dir, count, by):
    """Return (issues, linked history filenames from non-ID lines, IDs from D<n> lines)."""
    path = os.path.join(ctx_dir, "HANDOFF.md")
    found, linked, ids = [], set(), set()
    if not os.path.isfile(path):
        return found, linked, ids
    with open(path, encoding="utf-8-sig", errors="replace") as f:
        lines = f.read().splitlines()
    start = 0
    if lines and lines[0].strip() == "---":
        for i in range(1, len(lines)):
            if lines[i].strip() == "---":
                start = i + 1
                break
    hist = os.path.normpath(os.path.join(ctx_dir, "history"))
    sec, item, items = "", None, []
    for no, line in _ctx_impact.iter_lines(lines[start:], start=start + 1):
        if line.startswith("## "):
            sec, item = line[3:].strip(), None
            continue
        decisions = sec.lower().startswith("confirmed decisions") or sec.startswith("확정된 결정")
        targets = links(line)
        # Indented lines continue the previous list item.
        if decisions and (line.startswith("- ") or line.startswith("* ")):
            m = ITEM_ID.match(line)
            item = [no, False, (m.group(1) or m.group(2)) if m else ""]
            items.append(item)
        elif line.strip() and not line[:1].isspace():
            item = None
        if item is not None and targets:
            item[1] = True
        for t in targets:
            p = resolve(t, ctx_dir)
            if p is None:
                continue
            if not os.path.exists(p):
                found.append((no, "HANDOFF.md:%d broken link %s" % (no, t.strip())))
            elif decisions and item is not None and not item[2] and os.path.isfile(p) and _ctx_compat.same_path(os.path.dirname(p), hist):
                linked.add(os.path.basename(p))
    found += [(n, "HANDOFF.md:%d Confirmed Decisions item has no link" % n) for n, has, _ in items if not has]
    for n, _, i in items:
        if not i:
            continue
        ids.add(i)
        if i not in count:
            found.append((n, "HANDOFF.md:%d decision %s not found in history" % (n, i)))
        elif i in by:
            found.append((n, "HANDOFF.md:%d decision %s was superseded (by %s)" % (n, i, ", ".join(by[i]))))
    return [msg for _, msg in sorted(found)], linked, ids


def analyze(ctx_dir, today):
    hist = os.path.join(ctx_dir, "history")
    ds = scan(hist)
    new = [d for d in ds if d["id"]]
    count = {}
    for d in new:
        count[d["id"]] = count.get(d["id"], 0) + 1
    by = {}
    for d in new:
        for r in REF.findall(d["fields"].get("supersedes", "")):
            by.setdefault(r, []).append(d["id"])
    replaced = set(by)
    problems = []
    for d in ds:
        if d["file"][:10] < today:
            continue
        if not d["id"]:
            if d["file"][:10] > ID_REQUIRED_AFTER:
                problems.append("history/%s:%d decision heading is missing an ID" % (d["file"], d["line"]))
            continue
        at = "history/%s:%d %s" % (d["file"], d["line"], d["id"])
        for k in REQUIRED:
            if not d["fields"].get(k):
                problems.append("%s missing %s field" % (at, FIELD_LABEL[k]))
        who = d["fields"].get("decider")
        if who and not decider(who):
            problems.append("%s Decider must be one of user | agent proposed, user approved | agent (got %s)" % (at, who))
        if count[d["id"]] > 1:
            problems.append("%s duplicate ID (%d occurrences)" % (at, count[d["id"]]))
        for r in REF.findall(d["fields"].get("supersedes", "")):
            if r not in count:
                problems.append("%s supersedes unknown decision %s" % (at, r))
        for t in d["links"]:
            p = resolve(t, hist)
            if p is not None and not os.path.exists(p):
                problems.append("%s broken link %s" % (at, t.strip()))
    found, linked, ids = handoff(ctx_dir, count, by)
    problems += found
    problems += _ctx_impact.lint_dir(hist, since=today)
    who = [decider(d["fields"].get("decider", "")) for d in new]
    s = {
        "all": len(ds), "new": len(new), "old": len(ds) - len(new),
        "complete": sum(1 for d, w in zip(new, who) if w and all(d["fields"].get(k) for k in REQUIRED)),
        "user": who.count("user"), "approve": who.count("approve"), "agent": who.count("agent"),
        "replaced": sum(1 for d in new if d["id"] in replaced),
        # Legacy decisions have no superseding link, so treat them as active and match by linked history file.
        "outside": sum(1 for d in ds if d["id"] not in replaced and d["id"] not in ids and d["file"] not in linked),
        "next": "D%d" % (max([int(d["id"][1:]) for d in new] + [0]) + 1),
    }
    s["unknown"] = s["all"] - s["user"] - s["approve"] - s["agent"]
    return s, problems


def format_summary(s):
    return ("%d total (new %d, complete %d) · user %d · superseded %d · active outside HANDOFF %d · next ID %s"
            % (s["all"], s["new"], s["complete"], s["user"], s["replaced"], s["outside"], s["next"]))


def main():
    _ctx_compat.ensure_utf8_stdio()
    args = sys.argv[1:]
    if not args or (args[0], len(args)) not in (("report", 4), ("summary", 3), ("warn", 3)):
        sys.exit(__doc__.strip())
    s, problems = analyze(args[1], args[2])
    if args[0] == "summary":
        print(format_summary(s))
        print(len(problems))
        return
    if args[0] == "warn":
        if problems:
            print("ctx-save: decision check found %d issue(s). Save was not blocked; fix and save again." % len(problems))
            for p in problems:
                print("  " + p)
        return
    print("Decision log: %s" % args[3])
    print("  %d decisions · new format %d (complete %d) · legacy %d (missing fields unknown)"
          % (s["all"], s["new"], s["complete"], s["old"]))
    print("  deciders: user %d · agent proposed, user approved %d · agent %d · unknown %d"
          % (s["user"], s["approve"], s["agent"], s["unknown"]))
    print("  superseded %d · active outside HANDOFF %d (D<n> lines match that decision; lines without ID match their linked history file)"
          % (s["replaced"], s["outside"]))
    print("  next ID: %s" % s["next"])
    head = "Check (today %s history decisions & impacts, HANDOFF)" % args[2]
    if not problems:
        print(head + ": ok")
        return
    print("%s: %d issue(s)" % (head, len(problems)))
    for p in problems:
        print("  " + p)
    sys.exit(1)


if __name__ == "__main__":
    main()
