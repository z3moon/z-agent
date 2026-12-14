"""Local out-of-tree binding registry for worktree and dir-mode contexts.

Shared by _ctx-lib.sh, ctx-init, ctx-hook, ctx-remind, ctx-start, ctx-status, ctx-archive, and ctx-setup.
Bindings live in ~/.local/state/z-agent/links.json (machine-local state, never committed).
Linked worktrees also get a .z-context shortcut symlink, listed in info/exclude, that nothing reads back.
"""
import json
import os
import re
import subprocess
import sys
import unicodedata

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402
import _ctx_lang  # noqa: E402
import _ctx_strategy  # noqa: E402

SCHEMA_VERSION = 1
MODES = ("dir", "worktree")
SHORTCUT = ".z-context"


def state_dir():
    return os.path.join(_ctx_compat.home_dir(), ".local", "state", "z-agent")


def registry_path():
    return os.path.join(state_dir(), "links.json")


def lock_path():
    return os.path.join(state_dir(), "links.lock")


def canon(path):
    """Return NFC-normalized realpath after expanding ~."""
    return _ctx_compat.canon_path(path)


def _key(path):
    return _ctx_compat.path_key(path)


def _lock_file(path=None):
    lp = os.path.join(os.path.dirname(path), "links.lock") if path else lock_path()
    try:
        return _ctx_compat.acquire_lock(lp, timeout=10.0, poll=0.05)
    except TimeoutError as e:
        raise RuntimeError(str(e)) from e


def _worktree_git_dir(root):
    g = os.path.join(root, ".git")
    if os.path.islink(g) and os.path.isdir(g):
        return os.path.realpath(g)
    if os.path.isfile(g):
        try:
            with open(g, encoding="utf-8", errors="replace") as f:
                first = f.readline().strip()
        except OSError:
            return None
        if first.startswith("gitdir:"):
            gd = first[len("gitdir:"):].strip()
            if gd:
                if not os.path.isabs(gd):
                    gd = os.path.normpath(os.path.join(root, gd))
                return os.path.realpath(gd)
    return None


def _worktree_git_id(root):
    """Fingerprint a worktree's admin commondir so moves preserve identity while remove+add changes it."""
    gd = _worktree_git_dir(root)
    if gd:
        try:
            st = os.stat(os.path.join(gd, "commondir"))
            return [st.st_dev, st.st_ino, st.st_mtime_ns]
        except OSError:
            pass
    try:
        st = os.lstat(os.path.join(root, ".git"))
    except OSError:
        return None
    return [st.st_dev, st.st_ino, st.st_mtime_ns]


def is_live(root_c, entry):
    """Return False when root_c exists on disk but no longer matches a worktree entry's git_id."""
    if entry.get("mode") != "worktree":
        return True
    saved = entry.get("git_id")
    if not saved:
        return True
    if not os.path.isdir(root_c):
        return True
    return _worktree_git_id(root_c) == saved


def _extract_links(data, mode=None):
    raw = data.get("links") if isinstance(data, dict) else None
    if not isinstance(raw, dict):
        return {}
    out = {}
    for key, val in raw.items():
        if not isinstance(key, str) or not key or not isinstance(val, dict):
            continue
        m = val.get("mode", "")
        target = val.get("target", "")
        ws = val.get("workspace", "")
        if m not in MODES or not isinstance(target, str) or not target:
            continue
        if mode is not None and m != mode:
            continue
        k_nfc = unicodedata.normalize("NFC", key)
        item = {
            "mode": m,
            "workspace": ws if isinstance(ws, str) else "",
            "target": unicodedata.normalize("NFC", target),
        }
        gid = val.get("git_id")
        if m == "worktree" and isinstance(gid, list) and len(gid) == 3:
            item["git_id"] = gid
        out[k_nfc] = item
    return out


def load_links_quiet(mode=None, path=None):
    """Read raw bindings without failing on missing or corrupt files; validate hits via lookup_binding or is_live."""
    p = path or registry_path()
    if not os.path.isfile(p):
        return {}
    return _extract_links(_ctx_lang.read_json_quiet(p), mode=mode)


def lookup_binding(links, root, mode=None):
    """Look up a live binding in a loaded links dict, following git worktree moves via git_id."""
    if not links:
        return None
    root_c = canon(root)
    entry = links.get(root_c)
    if entry is None and _ctx_compat.IS_WINDOWS:
        root_k = _key(root_c)
        for k, val in links.items():
            if _key(k) == root_k:
                entry = val
                break
    if entry is not None and (mode is None or entry.get("mode") == mode) and is_live(root_c, entry):
        return entry
    if mode in (None, "worktree"):
        cur_gid = _worktree_git_id(root_c)
        if cur_gid is not None:
            for k, val in links.items():
                if val.get("mode") == "worktree" and val.get("git_id") == cur_gid and not os.path.isdir(k):
                    return val
    return None


def get_binding(root, mode=None, path=None):
    """Return {mode, workspace, target} for root if registered, else None."""
    links = load_links_quiet(mode=mode, path=path)
    return lookup_binding(links, root, mode=mode)


def has_ancestor_binding(start_dir, mode=None, path=None):
    """Return True if any strict ancestor of start_dir has an active binding."""
    links = load_links_quiet(mode=mode, path=path)
    if not links:
        return False
    by_key = {_key(k): v for k, v in links.items()} if _ctx_compat.IS_WINDOWS else links
    p = canon(start_dir)
    while True:
        parent = os.path.dirname(p)
        if parent == p:
            return False
        p = parent
        entry = by_key.get(_key(p) if _ctx_compat.IS_WINDOWS else p)
        if entry and is_live(p, entry) and os.path.isdir(entry["target"]):
            return True


def _load_strict_registry(path):
    data = _ctx_lang.read_json_strict(path, allow_symlink=False)
    if not data:
        return {"version": SCHEMA_VERSION, "links": {}}
    links = data.get("links")
    if links is None:
        links = {}
    if not isinstance(links, dict):
        raise ValueError("'links' must be a JSON object in %s" % _ctx_lang.short_path(path))
    out = dict(data)
    out.setdefault("version", SCHEMA_VERSION)
    out["links"] = dict(links)
    return out


def set_binding(root, mode, workspace, target, path=None):
    """Record or update a binding under links.lock."""
    if mode not in MODES:
        raise ValueError("invalid binding mode: %s" % mode)
    p = path or registry_path()
    root_c = canon(root)
    target_c = canon(target)
    entry = {"mode": mode, "workspace": workspace, "target": target_c}
    if mode == "worktree":
        gid = _worktree_git_id(root_c)
        if gid is not None:
            entry["git_id"] = gid
    lk = _lock_file(path=p)
    try:
        data = _load_strict_registry(p)
        links = data["links"]
        root_k = _key(root_c)
        stale_keys = [
            k for k, v in links.items()
            if (k != root_c and _key(k) == root_k)
            or (mode == "worktree" and "git_id" in entry and k != root_c
                and isinstance(v, dict) and v.get("mode") == "worktree"
                and v.get("git_id") == entry["git_id"] and not os.path.isdir(k))
        ]
        if not stale_keys and links.get(root_c) == entry:
            return False
        for k in stale_keys:
            links.pop(k, None)
        links[root_c] = entry
        _ctx_lang.write_json_atomic(p, data, sweep=True)
        return True
    finally:
        _ctx_compat.release_lock(lk)


def rekey_moved(root, workspace, target, path=None):
    """Migrate a moved worktree's binding key to root when matched only via git_id."""
    p = path or registry_path()
    links = load_links_quiet(mode="worktree", path=p)
    if not links:
        return False
    root_c = canon(root)
    existing = links.get(root_c)
    if existing is None and _ctx_compat.IS_WINDOWS:
        root_k = _key(root_c)
        existing = next((v for k, v in links.items() if _key(k) == root_k), None)
    if existing is not None and is_live(root_c, existing):
        return False
    entry = lookup_binding(links, root_c, mode="worktree")
    if not entry or not _ctx_compat.same_path(entry["target"], target):
        return False
    return set_binding(root_c, "worktree", workspace or entry.get("workspace", ""), target, path=p)


def remove_binding(root, mode=None, path=None):
    """Remove a binding (optionally matching mode) and return its previous target, or ''."""
    p = path or registry_path()
    root_c = canon(root)
    root_k = _key(root_c)
    lk = _lock_file(path=p)
    try:
        if not os.path.lexists(p):
            return ""
        data = _load_strict_registry(p)
        links = data["links"]
        removed = None
        for k in list(links.keys()):
            if _key(k) != root_k:
                continue
            val = links[k]
            if mode is not None and (not isinstance(val, dict) or val.get("mode") != mode):
                continue
            removed = links.pop(k)
        if removed is None and mode in (None, "worktree"):
            cur_gid = _worktree_git_id(root_c)
            if cur_gid is not None:
                for k in list(links.keys()):
                    val = links[k]
                    if (isinstance(val, dict) and val.get("mode") == "worktree"
                            and val.get("git_id") == cur_gid and not os.path.isdir(k)):
                        removed = links.pop(k)
                        break
        if removed is None:
            return ""
        if links:
            _ctx_lang.write_json_atomic(p, data, sweep=True)
        else:
            try:
                os.unlink(p)
            except OSError:
                _ctx_lang.write_json_atomic(p, data, sweep=True)
        if isinstance(removed, dict) and isinstance(removed.get("target"), str):
            return removed["target"]
        return ""
    finally:
        _ctx_compat.release_lock(lk)


def inspect_registry(path=None):
    """Inspect links.json and return (links, stale, warnings)."""
    p = path or registry_path()
    if not os.path.lexists(p):
        return {}, [], []
    try:
        data = _ctx_lang.read_json_strict(p, allow_symlink=False)
    except (OSError, ValueError) as e:
        return {}, [], [str(e)]
    warns = []
    raw_links = data.get("links")
    if not isinstance(raw_links, dict):
        return {}, [], ["invalid 'links' object in %s" % _ctx_lang.short_path(p)]
    links = {}
    stale = []
    for key, val in sorted(raw_links.items()):
        if not isinstance(key, str) or not key or not isinstance(val, dict):
            warns.append("malformed binding entry %r in %s" % (key, _ctx_lang.short_path(p)))
            continue
        m = val.get("mode", "")
        target = val.get("target", "")
        ws = val.get("workspace", "")
        if m not in MODES or not isinstance(target, str) or not target:
            warns.append("malformed binding entry for %s in %s" % (_ctx_lang.short_path(key), _ctx_lang.short_path(p)))
            continue
        links[key] = {"mode": m, "workspace": ws if isinstance(ws, str) else "", "target": target}
        missing = []
        if not os.path.isdir(key):
            missing.append("directory missing")
        elif m == "worktree" and isinstance(val.get("git_id"), list) and len(val.get("git_id")) == 3:
            cur_gid = _worktree_git_id(key)
            if cur_gid is None:
                missing.append("not a git worktree")
            elif cur_gid != val.get("git_id"):
                missing.append("worktree replaced")
        if not os.path.isdir(target):
            missing.append("context missing" if m == "worktree" else "workspace missing")
        if missing:
            stale.append((key, m, target, ", ".join(missing)))
    return links, stale, warns


def _match_targets(only):
    wanted = set()
    for p in only:
        if not p:
            continue
        norm = lambda s: os.path.normcase(s) if _ctx_compat.IS_WINDOWS else s
        wanted.add(norm(unicodedata.normalize("NFC", p)))
        exp = _ctx_compat.expand_user(p)
        wanted.add(norm(unicodedata.normalize("NFC", os.path.abspath(exp))))
        wanted.add(_key(p))
    return wanted


def prune_bindings(path=None, only=None):
    """Remove stale bindings (all, or restricted to paths in only)."""
    p = path or registry_path()
    wanted = _match_targets(only) if only else None
    lk = _lock_file(path=p)
    try:
        if not os.path.lexists(p):
            return []
        data = _load_strict_registry(p)
        links = data["links"]
        pruned = []
        for key in sorted(list(links.keys())):
            cmp_key = os.path.normcase(unicodedata.normalize("NFC", key)) if _ctx_compat.IS_WINDOWS else unicodedata.normalize("NFC", key)
            if wanted is not None and cmp_key not in wanted:
                continue
            val = links[key]
            raw_m = val.get("mode", "") if isinstance(val, dict) else ""
            raw_t = val.get("target", "") if isinstance(val, dict) else ""
            m = raw_m if isinstance(raw_m, str) else ""
            target = raw_t if isinstance(raw_t, str) else ""
            reasons = []
            if m not in MODES:
                reasons.append("invalid mode")
            if not os.path.isdir(key):
                reasons.append("directory missing")
            elif m == "worktree" and isinstance(val, dict) and isinstance(val.get("git_id"), list) and len(val.get("git_id")) == 3:
                cur_gid = _worktree_git_id(key)
                if cur_gid is None:
                    reasons.append("not a git worktree")
                elif cur_gid != val.get("git_id"):
                    reasons.append("worktree replaced")
            if not target or not os.path.isdir(target):
                reasons.append("context missing" if m == "worktree" else "workspace missing")
            if reasons:
                links.pop(key)
                pruned.append((key, m or "?", target or "?", ", ".join(reasons)))
        if pruned:
            if links:
                _ctx_lang.write_json_atomic(p, data, sweep=True)
            else:
                try:
                    os.unlink(p)
                except OSError:
                    _ctx_lang.write_json_atomic(p, data, sweep=True)
        return pruned
    finally:
        _ctx_compat.release_lock(lk)


def _read_handoff_meta(handoff_path, local_host):
    meta = {"status": "", "branch": "", "topic": "", "updated": "", "other_hosts": [], "summary": ""}
    try:
        with open(handoff_path, encoding="utf-8-sig", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return meta
    if not lines or lines[0].strip() != "---":
        return meta
    end = None
    in_wt = False
    for i, line in enumerate(lines[1:], start=1):
        s = line.strip()
        if s == "---":
            end = i
            break
        if line.startswith(("status:", "branch:", "topic:", "updated:")):
            k, v = line.split(":", 1)
            meta[k] = _ctx_strategy._scalar(v)
            in_wt = False
        elif line.startswith("worktrees:"):
            in_wt = True
        elif in_wt and line[:1] in (" ", "\t"):
            if s.startswith("- "):
                item = _ctx_strategy._scalar(s[2:])
                if ": " in item:
                    host = item.split(": ", 1)[0].strip()
                    if host and host != local_host and host not in meta["other_hosts"]:
                        meta["other_hosts"].append(host)
        elif s and not s.startswith("#"):
            in_wt = False
    if end is not None:
        in_sec = False
        for line in lines[end + 1:]:
            s = line.strip()
            if s.startswith("## "):
                if in_sec:
                    break
                if s.lower() in ("## current status", "## 현재 상태"):
                    in_sec = True
                continue
            if not in_sec or not s or s.startswith("<!--"):
                continue
            clean = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", s)
            meta["summary"] = clean if len(clean) <= 100 else clean[:99] + "…"
            break
    return meta


def _branch_state(ws_dir, branch):
    if not branch:
        return ""
    wj = os.path.join(ws_dir, "workspace.json")
    try:
        with open(wj, encoding="utf-8-sig", errors="replace") as f:
            repo = json.load(f).get("path", "")
    except (OSError, ValueError):
        return ""
    if not isinstance(repo, str) or not repo:
        return ""
    repo_exp = _ctx_compat.expand_user(repo)
    if not os.path.isdir(repo_exp):
        return ""
    cmd = (["git", "-C", repo_exp] if os.path.exists(os.path.join(repo_exp, ".git"))
           else ["git", "--git-dir=" + repo_exp])
    p = subprocess.run(cmd + ["show-ref", "--verify", "--quiet", "refs/heads/" + branch],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return "exists" if p.returncode == 0 else "missing"


def stale_report(path=None):
    """Build a read-only report of stale bindings and their active contexts or topics."""
    p = path or registry_path()
    if os.path.lexists(p):
        _load_strict_registry(p)
    links, stale, warns = inspect_registry(path=p)
    local_host = _ctx_compat.host_name()
    out = ["WARN: %s" % w for w in warns]
    for key, m, target, reason in stale:
        ws = links.get(key, {}).get("workspace", "") or os.path.basename(
            os.path.dirname(target) if m == "worktree" else target)
        out.append("[%s] %s -> %s (%s)" % (m, _ctx_lang.short_path(key), _ctx_lang.short_path(target), reason))
        if m == "worktree":
            h = os.path.join(target, "HANDOFF.md")
            if os.path.isfile(h):
                meta = _read_handoff_meta(h, local_host)
                ws_dir = os.path.dirname(target)
                cname = os.path.basename(target)
                bstate = _branch_state(ws_dir, meta["branch"])
                bdesc = "%s (%s)" % (meta["branch"], bstate) if meta["branch"] and bstate else (meta["branch"] or "none")
                hosts = "; other hosts: %s" % ", ".join(meta["other_hosts"]) if meta["other_hosts"] else ""
                out.append("  context : %s/%s (status %s, branch %s, updated %s%s)"
                           % (ws, cname, meta["status"] or "?", bdesc, meta["updated"] or "?", hosts))
                if meta["status"] == "active":
                    out.append("  archive : ctx-archive -w %s %s --abandoned|--merged" % (ws, cname))
            else:
                out.append("  context : (none)")
        elif m == "dir":
            topics = []
            if os.path.isdir(target):
                for name in sorted(os.listdir(target)):
                    h = os.path.join(target, name, "HANDOFF.md")
                    if not os.path.isfile(h):
                        continue
                    meta = _read_handoff_meta(h, local_host)
                    if meta["topic"]:
                        topics.append((name, meta))
            if topics:
                for tname, meta in topics:
                    tail = " — " + meta["summary"] if meta["summary"] else ""
                    out.append("  topic   : %s (status %s, updated %s)%s"
                               % (tname, meta["status"] or "?", meta["updated"] or "?", tail))
                out.append("  archive : ctx-archive -w %s <topic> --abandoned|--merged" % ws)
            else:
                out.append("  topics  : (none)")
    return out


def _list_repo_worktrees(repo_path):
    """Return live linked worktree paths for a regular or bare git repo."""
    if os.path.exists(os.path.join(repo_path, ".git")):
        cmd = ["git", "-C", repo_path, "worktree", "list", "--porcelain"]
    else:
        cmd = ["git", "--git-dir=" + repo_path, "worktree", "list", "--porcelain"]
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                       encoding="utf-8", errors="replace")
    if p.returncode != 0:
        return []
    out = []
    cur_wt, cur_bare, cur_prunable = None, False, False
    for line in p.stdout.splitlines() + [""]:
        if not line:
            if cur_wt and not cur_bare and not cur_prunable and os.path.isdir(cur_wt):
                # Linked worktrees have a .git file rather than a .git directory.
                if os.path.isfile(os.path.join(cur_wt, ".git")):
                    out.append(cur_wt)
            cur_wt, cur_bare, cur_prunable = None, False, False
        elif line.startswith("worktree "):
            cur_wt = line[9:]
        elif line == "bare":
            cur_bare = True
        elif line == "prunable" or line.startswith("prunable "):
            cur_prunable = True
    return out


def find_legacy_symlinks(ws_root):
    """Find legacy .agent-context symlinks belonging to workspaces under ws_root."""
    if not ws_root or not os.path.isdir(ws_root):
        return []
    found = []
    seen = set()
    for ws in sorted(os.listdir(ws_root)):
        ws_dir = os.path.join(ws_root, ws)
        if os.path.islink(ws_dir) or not os.path.isdir(ws_dir):
            continue
        wj = os.path.join(ws_dir, "workspace.json")
        if not os.path.isfile(wj):
            continue
        try:
            with open(wj, encoding="utf-8-sig", errors="replace") as f:
                owner = json.load(f).get("path", "")
        except (OSError, ValueError):
            continue
        if not isinstance(owner, str) or not owner:
            continue
        owner_exp = _ctx_compat.expand_user(owner)
        if not os.path.isdir(owner_exp):
            continue
        ws_real = canon(ws_dir)
        dir_link = os.path.join(owner_exp, ".agent-context")
        if _ctx_compat.is_link(dir_link) and os.path.isdir(dir_link) and _ctx_compat.same_path(dir_link, ws_real):
            root_c = canon(owner_exp)
            if root_c not in seen:
                seen.add(root_c)
                found.append((root_c, "dir", ws, ws_real, dir_link))
        for wt in _list_repo_worktrees(owner_exp):
            wt_link = os.path.join(wt, ".agent-context")
            if not (_ctx_compat.is_link(wt_link) and os.path.isdir(wt_link)):
                continue
            target_c = canon(wt_link)
            if _ctx_compat.same_path(os.path.dirname(target_c), ws_real) and os.path.isfile(os.path.join(target_c, "HANDOFF.md")):
                root_c = canon(wt)
                if root_c not in seen:
                    seen.add(root_c)
                    found.append((root_c, "worktree", ws, target_c, wt_link))
    return found


def migrate_legacy(ws_root, path=None):
    """Register legacy .agent-context symlinks in links.json and remove them unless a different live binding exists."""
    p = path or registry_path()
    existing_links = _extract_links(_load_strict_registry(p))
    items = find_legacy_symlinks(ws_root)
    results = []
    for root_c, mode, ws, target_c, link_path in items:
        existing = lookup_binding(existing_links, root_c, mode=mode)
        if existing and os.path.isdir(existing["target"]) and not _ctx_compat.same_path(existing["target"], target_c):
            results.append(("SKIP", root_c, mode, ws, target_c, existing["target"]))
            continue
        set_binding(root_c, mode, ws, target_c, path=p)
        _ctx_compat.remove_link(link_path)
        results.append(("OK", root_c, mode, ws, target_c, ""))
    return results


def _is_our_shortcut(link, ws_root):
    if not _ctx_compat.is_link(link):
        return False
    t = os.path.normpath(os.path.join(os.path.dirname(link), _ctx_compat.read_link(link)))
    norm = lambda s: os.path.normcase(s) if _ctx_compat.IS_WINDOWS else s
    roots = (norm(os.path.normpath(ws_root)), _key(ws_root))
    if any(p.startswith(r + os.sep) for p in (norm(t), _key(t)) for r in roots):
        return True
    # A dangling .../workspaces/<ws>/<name> link is ours from before the context repo moved.
    parts = t.split(os.sep)
    return not os.path.exists(t) and len(parts) >= 3 and parts[-3] == "workspaces"


def _exclude_shortcut(root):
    p = subprocess.run(["git", "-C", root, "rev-parse", "--path-format=absolute", "--git-path", "info/exclude"],
                       stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, encoding="utf-8", errors="replace")
    ex = p.stdout.strip()
    if p.returncode != 0 or not ex:
        raise OSError("cannot locate info/exclude for %s" % _ctx_lang.short_path(root))
    content = ""
    if os.path.isfile(ex):
        with open(ex, encoding="utf-8", errors="replace") as f:
            content = f.read()
    lines = content.splitlines()
    if "/" + SHORTCUT in lines or SHORTCUT in lines:
        return
    os.makedirs(os.path.dirname(ex), exist_ok=True)
    with open(ex, "a", encoding="utf-8", newline="\n") as f:
        f.write(("\n" if content and not content.endswith("\n") else "") + "/" + SHORTCUT + "\n")


def ensure_shortcut(root, target, ws_root):
    """Point root/.z-context at target unless the path belongs to the user. Returns a warning or ''."""
    link = os.path.join(root, SHORTCUT)
    if _ctx_compat.is_link(link) and _ctx_compat.read_link(link) == target:
        _exclude_shortcut(root)
        return ""
    if os.path.lexists(link) and not _is_our_shortcut(link, ws_root):
        return "%s exists and is not a z-agent shortcut, so it was left as is." % _ctx_lang.short_path(link)
    tracked = subprocess.run(["git", "-C", root, "ls-files", "--error-unmatch", "--", SHORTCUT],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if tracked.returncode == 0:
        return "%s is tracked by git, so no shortcut was created." % _ctx_lang.short_path(link)
    # Exclude first so the link never shows up as untracked.
    _exclude_shortcut(root)
    _ctx_compat.replace_symlink(target, link, is_dir=True)
    return ""


def remove_shortcut(root, ws_root):
    """Remove root/.z-context if it is our shortcut and return its old target, else ''."""
    link = os.path.join(root, SHORTCUT)
    if not _is_our_shortcut(link, ws_root):
        return ""
    old = _ctx_compat.read_link(link)
    _ctx_compat.remove_link(link)
    return old


def _cli(argv):
    _ctx_compat.ensure_utf8_stdio()
    cmd = argv[0] if argv else ""
    args = argv[1:]
    if cmd == "check" and not args:
        _load_strict_registry(registry_path())
        return 0
    if cmd == "get" and len(args) in (1, 2):
        mode = args[1] if len(args) == 2 else None
        entry = get_binding(args[0], mode=mode)
        if entry:
            print(entry["target"])
        return 0
    if cmd == "has" and len(args) in (1, 2):
        mode = args[1] if len(args) == 2 else None
        return 0 if get_binding(args[0], mode=mode) else 1
    if cmd == "has-ancestor" and len(args) in (1, 2):
        mode = args[1] if len(args) == 2 else None
        return 0 if has_ancestor_binding(args[0], mode=mode) else 1
    if cmd == "set" and len(args) == 4:
        set_binding(args[0], args[1], args[2], args[3])
        return 0
    if cmd == "remove" and len(args) in (1, 2):
        mode = args[1] if len(args) == 2 else None
        target = remove_binding(args[0], mode=mode)
        if target:
            print(target)
        return 0
    if cmd == "prune":
        for root, mode, target, reason in prune_bindings(only=args or None):
            print("%s\t%s\t%s\t%s" % (root, mode, target, reason))
        return 0
    if cmd == "stale-report" and not args:
        for line in stale_report():
            print(line)
        return 0
    if cmd == "migrate" and len(args) == 1:
        for status, root, mode, ws, target, cur in migrate_legacy(args[0]):
            print("%s\t%s\t%s\t%s\t%s\t%s" % (status, root, mode, ws, target, cur or "-"))
        return 0
    if cmd == "shortcut-set" and len(args) == 3:
        warn = ensure_shortcut(*args)
        if warn:
            sys.stderr.write("ctx: %s\n" % warn)
        return 0
    if cmd == "shortcut-remove" and len(args) == 2:
        old = remove_shortcut(*args)
        if old:
            print(old)
        return 0
    if cmd == "setup-check" and len(args) in (0, 1):
        ws_root = args[0] if args else ""
        links, stale, warns = inspect_registry()
        for w in warns:
            print("WARN\tlinks: %s" % w)
        for root, mode, target, reason in stale:
            print("WARN\tlinks: stale %s binding %s -> %s (%s). Prune with ctx-init --prune"
                  % (mode, _ctx_lang.short_path(root), _ctx_lang.short_path(target), reason))
        if links and not stale and not warns:
            noun = "binding" if len(links) == 1 else "bindings"
            print("OK\tlinks: %d local context %s (%s)"
                  % (len(links), noun, _ctx_lang.short_path(registry_path())))
        if ws_root:
            for root, mode, _, target, _ in find_legacy_symlinks(ws_root):
                print("WARN\tlinks: legacy .agent-context symlink at %s (%s -> %s). Migrate with ctx-setup --migrate-links"
                      % (_ctx_lang.short_path(root), mode, _ctx_lang.short_path(target)))
        return 0
    sys.stderr.write("ctx: invalid _ctx_links.py command: %s\n" % " ".join(argv))
    return 1


if __name__ == "__main__":
    try:
        sys.exit(_cli(sys.argv[1:]))
    except (OSError, RuntimeError, ValueError) as exc:
        sys.stderr.write("ctx: %s\n" % exc)
        sys.exit(1)
