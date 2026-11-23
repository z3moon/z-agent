#!/usr/bin/env python3
"""Evaluate workspace lessons (lessons/*.md) against a worktree or directory.

Usage
  _ctx_lessons.py render  <lessons_dir> <repo> [--ref REV]
  _ctx_lessons.py expired <lessons_dir> <repo> --ref REV

  render   Print full text when applicable, reason + full text when unverified,
           and title only when not applicable.
  expired  Print lessons whose tree conditions are false at REV (ignores host conditions).
  Passing an empty <repo> marks tree conditions as unverified (non-git directory).

Supported applies_if conditions (all must be true; arbitrary shell commands are rejected)
  tree_has / tree_lacks: <path>             whether <path> exists in REV's tree
  tree_grep: <fixed string> in <path>       whether <path> in REV contains <fixed string>
  contains_commit / lacks_commit: <sha>     whether REV contains <sha>
  host_has / host_lacks: <path or command>  file check when '/' is present, PATH lookup otherwise
  os: linux | darwin
  applies_if: always                        always applies
"""
# Evaluate tree conditions against commits so sparse-checkout omissions still match.
import os
import platform
import re
import shutil
import subprocess
import sys

TREE_KINDS = ("tree_has", "tree_lacks", "tree_grep", "contains_commit", "lacks_commit")
HOST_KINDS = ("os", "host_has", "host_lacks")
# Keep per-command timeout short so SessionStart hooks finish within budget.
TIMEOUT = 3


def git(repo, *args):
    try:
        return subprocess.run(["git", "-C", repo] + list(args), stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=TIMEOUT).returncode
    except (OSError, subprocess.TimeoutExpired):
        return None


def parse(path):
    with open(path, encoding="utf-8-sig", errors="replace") as f:
        text = f.read()
    fm, body = {}, text
    m = re.match(r"---[ \t]*\n(.*?)\n---[ \t]*(?:\n|$)", text, re.S)
    if m:
        body = text[m.end():]
        key = None
        for line in m.group(1).splitlines():
            if line.startswith("  - ") and key:
                if not isinstance(fm.get(key), list):
                    fm[key] = []
                fm[key].append(line[4:].strip())
            elif ":" in line and not line.startswith(" "):
                key, _, val = line.partition(":")
                key, val = key.strip(), val.strip()
                fm[key] = val if val else []
    h1 = re.search(r"^# (.+)$", body, re.M)
    title = h1.group(1).strip() if h1 else os.path.basename(path)
    body = (body[h1.end():] if h1 else body).strip()
    return fm, title, body


def check(cond, repo, ref, ref_ok):
    """Return (True/False/None, reason when None)."""
    kind, _, val = cond.partition(":")
    kind, val = kind.strip(), val.strip()
    if kind == "os":
        return platform.system().lower() == val.lower(), ""
    if kind in ("host_has", "host_lacks"):
        found = os.path.exists(os.path.expanduser(val)) if "/" in val else shutil.which(val) is not None
        return found == (kind == "host_has"), ""
    if kind not in TREE_KINDS:
        return None, "unknown condition %s" % kind
    if not repo:
        return None, "not a git directory"
    if not ref_ok():
        return None, "cannot read %s" % ref
    if kind in ("tree_has", "tree_lacks"):
        rc = git(repo, "cat-file", "-e", "%s:%s" % (ref, val))
        if rc is None:
            return None, "git timed out"
        return (rc == 0) == (kind == "tree_has"), ""
    if kind == "tree_grep":
        needle, sep, path = val.rpartition(" in ")
        if not sep or not needle or not path:
            return None, "tree_grep format is '<string> in <path>'"
        rc = git(repo, "grep", "-q", "-F", "-e", needle, ref, "--", path)
        if rc not in (0, 1):
            return None, "git grep failed"
        return rc == 0, ""
    # Cherry-picks and squashes change commit hashes, so prefer tree_grep when possible.
    if git(repo, "cat-file", "-e", val + "^{commit}") != 0:
        return None, "commit %s not found in this repo" % val
    rc = git(repo, "merge-base", "--is-ancestor", val, ref)
    if rc not in (0, 1):
        return None, "merge-base failed"
    return (rc == 0) == (kind == "contains_commit"), ""


def judge(fm, repo, ref, ref_ok, host=True):
    """Return ('yes'|'no'|'unknown', failing condition or unverified reason)."""
    conds = fm.get("applies_if")
    if conds == "always":
        return "yes", ""
    if not isinstance(conds, list) or not conds:
        return "unknown", "missing applies_if"
    unknown = []
    for cond in conds:
        if not host and cond.partition(":")[0].strip() in HOST_KINDS:
            continue
        ok, why = check(cond, repo, ref, ref_ok)
        if ok is False:
            return "no", cond
        if ok is None:
            unknown.append(why)
    return ("unknown", "; ".join(unknown)) if unknown else ("yes", "")


def load(lessons_dir, repo, ref, host=True):
    if not os.path.isdir(lessons_dir):
        return []
    try:
        names = sorted(n for n in os.listdir(lessons_dir) if n.endswith(".md"))
    except OSError as e:
        base = os.path.basename(os.path.normpath(lessons_dir))
        return [{"id": base, "title": base, "body": "", "verdict": "unknown",
                 "why": "parse error: %s" % e, "source": "", "confirmed": "?"}]
    if not names:
        return []
    # Verify ref lazily so workspaces without tree conditions skip git rev-parse.
    cached_ref_ok = [None]

    def ref_ok():
        if cached_ref_ok[0] is None:
            # Guard against empty repo because git -C "" opens the current directory.
            cached_ref_ok[0] = bool(repo) and git(repo, "rev-parse", "--verify", "-q", ref + "^{commit}") == 0
        return cached_ref_ok[0]

    out = []
    for name in names:
        path = os.path.join(lessons_dir, name)
        try:
            fm, title, body = parse(path)
            verdict, why = judge(fm, repo, ref, ref_ok, host)
            observed = fm.get("observed") or []
            if not isinstance(observed, list):
                observed = [observed]
            out.append({"id": fm.get("id") or name[:-3], "title": title, "body": body, "verdict": verdict,
                        "why": why, "source": ", ".join(observed), "confirmed": fm.get("confirmed") or "?"})
        except Exception as e:
            out.append({"id": name[:-3], "title": name, "body": "", "verdict": "unknown",
                        "why": "parse error: %s" % e, "source": "", "confirmed": "?"})
    return out


def render(lessons, label, ref, repo):
    if not lessons:
        return ""
    basis = "evaluated against %s of this worktree" % ref if repo else "not a git directory, tree conditions unverified"
    lines = ["## Lessons (%s, %s)" % (label, basis), ""]
    for verdict, tag in (("yes", "applies"), ("unknown", "unverified")):
        for l in lessons:
            if l["verdict"] != verdict:
                continue
            head = "### %s %s · %s" % (l["id"], l["title"], tag)
            if verdict == "unknown":
                head += " (%s)" % l["why"]
            lines.append(head)
            if l["body"]:
                lines.append(l["body"])
            lines += ["source %s · confirmed %s" % (l["source"] or "?", l["confirmed"]), ""]
    no = [l for l in lessons if l["verdict"] == "no"]
    if no:
        lines.append("Not applicable (condition false, title only).")
        lines += ["- %s %s (false `%s`)" % (l["id"], l["title"], l["why"]) for l in no]
    return "\n".join(lines).rstrip() + "\n"


def main():
    args = sys.argv[1:]
    ref = "HEAD"
    if "--ref" in args:
        i = args.index("--ref")
        if i + 1 >= len(args):
            sys.exit(__doc__.strip())
        ref = args[i + 1]
        del args[i:i + 2]
    if len(args) != 3 or args[0] not in ("render", "expired"):
        sys.exit(__doc__.strip())
    mode, lessons_dir, repo = args
    label = "/".join(os.path.normpath(lessons_dir).split(os.sep)[-3:])
    if mode == "render":
        sys.stdout.write(render(load(lessons_dir, repo, ref), label, ref, repo))
    else:
        for l in load(lessons_dir, repo, ref, host=False):
            if l["verdict"] == "no":
                print("  %s %s (false `%s`)" % (l["id"], l["title"], l["why"]))


if __name__ == "__main__":
    main()
