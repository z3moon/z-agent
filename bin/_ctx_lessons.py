#!/usr/bin/env python3
"""Evaluate workspace lessons (_lessons/*.md) against a worktree or directory.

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
  host_has / host_lacks: <path or command>  file check when a path separator or drive is present, PATH lookup otherwise
  os: linux | darwin | windows
  applies_if: always                        always applies
"""
# Evaluate tree conditions against commits so sparse-checkout omissions still match.
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402

TREE_KINDS = ("tree_has", "tree_lacks", "tree_grep", "contains_commit", "lacks_commit")
HOST_KINDS = ("os", "host_has", "host_lacks")
# Keep per-command timeout and total budget short so SessionStart hooks finish within 4s.
TIMEOUT = 2.0
BUDGET = 2.0


def _env_float(name, default):
    raw = os.environ.get(name, "")
    if not raw:
        return default
    try:
        val = float(raw)
        return val if val > 0 else default
    except ValueError:
        return default


def git_run(repo, args, capture=False, timeout=TIMEOUT):
    if timeout is not None and timeout <= 0:
        return ("timeout", "") if capture else "timeout"
    try:
        p = subprocess.run(
            ["git", "-C", repo] + list(args),
            stdout=subprocess.PIPE if capture else subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout,
        )
        if capture:
            return p.returncode, p.stdout.decode("utf-8", "replace")
        return p.returncode
    except subprocess.TimeoutExpired:
        return ("timeout", "") if capture else "timeout"
    except OSError:
        return (None, "") if capture else None


def load_cache(path):
    if not path or not os.path.isfile(path):
        return {}
    try:
        with open(path, encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_cache(path, data):
    if not path:
        return
    tmp = "%s.%d.tmp" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            json.dump(data, f, separators=(",", ":"))
        _ctx_compat.atomic_replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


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


def _key(*parts):
    return json.dumps(parts, separators=(",", ":"))


def check(cond, repo, ref, ctx):
    """Return (True/False/None, reason when None)."""
    kind, _, val = cond.partition(":")
    kind, val = kind.strip(), val.strip()
    if kind == "os":
        return platform.system().lower() == val.lower(), ""
    if kind in ("host_has", "host_lacks"):
        is_path = "/" in val or "\\" in val or (len(val) >= 2 and val[1] == ":")
        found = os.path.exists(_ctx_compat.expand_user(val)) if is_path else shutil.which(val) is not None
        return found == (kind == "host_has"), ""
    if kind not in TREE_KINDS:
        return None, "unknown condition %s" % kind
    if not repo:
        return None, "not a git directory"
    info = ctx["ref_info"]()
    if info == "timeout":
        return None, "lesson evaluation timed out"
    if not info:
        return None, "cannot read %s" % ref
    commit_oid, tree_oid = info
    cache = ctx["cache"]

    if kind in ("tree_has", "tree_lacks"):
        k = _key("th", tree_oid, val)
        if k in cache:
            exists, why = cache[k]
        else:
            t = ctx["cmd_timeout"]()
            if t <= 0:
                return None, "lesson evaluation timed out"
            rc = git_run(repo, ["cat-file", "-e", "%s:%s" % (ref, val)], timeout=t)
            if rc == "timeout":
                exists, why = None, "git timed out"
            elif rc is None:
                exists, why = None, "git failed"
            else:
                exists, why = (rc == 0), ""
            cache[k] = [exists, why]
            ctx["dirty"] = True
        if exists is None:
            return None, why
        return exists == (kind == "tree_has"), ""

    if kind == "tree_grep":
        needle, sep, path = val.rpartition(" in ")
        if not sep or not needle or not path:
            return None, "tree_grep format is '<string> in <path>'"
        obj_oid = ctx["path_oid"](commit_oid, tree_oid, path)
        if obj_oid == "timeout":
            return None, "lesson evaluation timed out"
        k = _key("tg_oid", obj_oid, needle) if obj_oid else _key("tg_ref", commit_oid, path, needle)
        if k in cache:
            matched, why = cache[k]
            return matched, why
        t = ctx["cmd_timeout"]()
        if t <= 0:
            return None, "lesson evaluation timed out"
        rc = git_run(repo, ["grep", "-q", "-F", "-e", needle, ref, "--", path], timeout=t)
        if rc == "timeout":
            res = (None, "git grep timed out")
        elif rc not in (0, 1):
            res = (None, "git grep failed")
        else:
            res = (rc == 0, "")
        cache[k] = [res[0], res[1]]
        ctx["dirty"] = True
        return res

    # Cherry-picks and squashes change commit hashes, so prefer tree_grep when possible.
    k = _key("cc", commit_oid, val)
    if k in cache:
        anc, why = cache[k]
    else:
        t = ctx["cmd_timeout"]()
        if t <= 0:
            return None, "lesson evaluation timed out"
        rc_cat = git_run(repo, ["cat-file", "-e", val + "^{commit}"], timeout=t)
        if rc_cat == "timeout":
            anc, why = None, "git timed out"
        elif rc_cat != 0:
            anc, why = None, "commit %s not found in this repo" % val
        else:
            t = ctx["cmd_timeout"]()
            if t <= 0:
                return None, "lesson evaluation timed out"
            rc = git_run(repo, ["merge-base", "--is-ancestor", val, ref], timeout=t)
            if rc == "timeout":
                anc, why = None, "git timed out"
            elif rc not in (0, 1):
                anc, why = None, "merge-base failed"
            else:
                anc, why = (rc == 0), ""
        cache[k] = [anc, why]
        ctx["dirty"] = True
    if anc is None:
        return None, why
    return anc == (kind == "contains_commit"), ""


def judge(fm, repo, ref, ctx, host=True):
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
        ok, why = check(cond, repo, ref, ctx)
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

    per_cmd = _env_float("CTX_LESSON_TIMEOUT", TIMEOUT)
    raw_deadline = os.environ.get("CTX_LESSON_DEADLINE", "")
    use_wall = False
    deadline = None
    if raw_deadline:
        try:
            deadline = float(raw_deadline)
            use_wall = True
        except ValueError:
            deadline = None
    if deadline is None:
        deadline = time.monotonic() + _env_float("CTX_LESSON_BUDGET", BUDGET)

    def cmd_timeout():
        rem = deadline - (time.time() if use_wall else time.monotonic())
        return min(per_cmd, rem) if rem > 0 else 0.0

    # Resolve commit and tree OIDs lazily so workspaces without tree conditions skip git.
    cached_ref = [False, None]

    def ref_info():
        if not cached_ref[0]:
            cached_ref[0] = True
            if not repo:
                cached_ref[1] = None
            else:
                t = cmd_timeout()
                if t <= 0:
                    cached_ref[1] = "timeout"
                else:
                    # Guard against empty repo because git -C "" opens the current directory.
                    rc, out = git_run(repo, ["log", "-1", "--format=%H%n%T", ref + "^{commit}", "--"],
                                      capture=True, timeout=t)
                    if rc == "timeout":
                        cached_ref[1] = "timeout"
                    elif rc == 0:
                        parts = out.splitlines()
                        cached_ref[1] = (parts[0], parts[1]) if len(parts) >= 2 else None
                    else:
                        cached_ref[1] = None
        return cached_ref[1]

    path_oids = {}

    def path_oid(commit_oid, tree_oid, path):
        if path in (".", "./"):
            return tree_oid
        if path.startswith(":") or any(c in path for c in "*?["):
            return None
        norm = path
        while norm.startswith("./"):
            norm = norm[2:]
        norm = norm.rstrip("/")
        if not norm:
            return tree_oid
        pk = (commit_oid, norm)
        if pk not in path_oids:
            t = cmd_timeout()
            if t <= 0:
                return "timeout"
            rc, out = git_run(repo, ["rev-parse", "-q", "--verify", "%s:%s" % (commit_oid, norm)],
                              capture=True, timeout=t)
            if rc == "timeout":
                return "timeout"
            path_oids[pk] = out.strip() if rc == 0 and out.strip() else None
        return path_oids[pk]

    cache_path = os.environ.get("CTX_LESSON_CACHE", "")
    ctx = {
        "ref_info": ref_info,
        "path_oid": path_oid,
        "cmd_timeout": cmd_timeout,
        "cache": load_cache(cache_path),
        "dirty": False,
    }

    out = []
    for name in names:
        path = os.path.join(lessons_dir, name)
        try:
            fm, title, body = parse(path)
            verdict, why = judge(fm, repo, ref, ctx, host)
            observed = fm.get("observed") or []
            if not isinstance(observed, list):
                observed = [observed]
            out.append({"id": fm.get("id") or name[:-3], "title": title, "body": body, "verdict": verdict,
                        "why": why, "source": ", ".join(observed), "confirmed": fm.get("confirmed") or "?"})
        except Exception as e:
            out.append({"id": name[:-3], "title": name, "body": "", "verdict": "unknown",
                        "why": "parse error: %s" % e, "source": "", "confirmed": "?"})
    if cache_path and ctx["dirty"]:
        save_cache(cache_path, ctx["cache"])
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
    _ctx_compat.ensure_utf8_stdio()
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
