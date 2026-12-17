"""Shared path resolution, context lookup, locking, and scoped git commits for all ctx-* CLIs."""
import datetime
import json
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402
import _ctx_handoff  # noqa: E402
import _ctx_links  # noqa: E402
import _ctx_strategy  # noqa: E402

DATA_EXCLUDES = (
    "*.o",
    "*.obj",
    "*.a",
    "*.so",
    "*.dylib",
    "*.dll",
    "*.exe",
    "*.pyc",
    "*.class",
)

_ASCII_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
_WIN_RESERVED_RE = re.compile(r"^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$")


class CtxError(Exception):
    """User-facing error formatted as 'ctx: <msg>' on stderr."""


def die(msg):
    sys.stderr.write("ctx: %s\n" % msg)
    sys.exit(1)


def today_str():
    return datetime.date.today().strftime("%Y-%m-%d")


class Paths(object):
    """Resolved code, data, strategy, and workspace root paths."""

    def __init__(self, code, bin_dir, data, strategy):
        self.code = code
        self.bin_dir = bin_dir
        self.data = data
        self.strategy = strategy
        self.ws_root = os.path.join(data, "workspaces") if data else ""


def load_paths(allow_broken_data=False, quiet_overrides=False):
    """Resolve code, context data, and strategy paths, announcing test overrides on stderr."""
    bin_dir = _ctx_compat.canon_path(os.path.dirname(os.path.realpath(__file__)))
    code = os.path.dirname(bin_dir)

    override_ctx = os.environ.get("Z_AGENT_CONTEXT", "")
    if override_ctx:
        data = override_ctx
        if not quiet_overrides:
            sys.stderr.write("ctx: context location overridden by Z_AGENT_CONTEXT=%s (for testing)\n" % data)
    else:
        ctx_link = os.path.join(code, ".context")
        if _ctx_compat.is_link(ctx_link) or os.path.exists(ctx_link):
            if os.path.isdir(ctx_link):
                data = _ctx_compat.canon_path(ctx_link)
            elif allow_broken_data or os.environ.get("CTX_ALLOW_BROKEN_DATA"):
                data = ""
            else:
                target = _ctx_compat.read_link(ctx_link) if _ctx_compat.is_link(ctx_link) else ctx_link
                die(
                    "%s/.context is a broken symlink (%s).\n"
                    "  If the context repo moved, ask the user for its path and run %s/ctx-setup --context <path>."
                    % (code, target, bin_dir)
                )
        else:
            data = code

    override_str = os.environ.get("Z_AGENT_STRATEGY", "")
    if override_str:
        strategy = override_str
        if not quiet_overrides:
            sys.stderr.write("ctx: strategy location overridden by Z_AGENT_STRATEGY=%s (for testing)\n" % strategy)
    else:
        strategy = os.path.join(code, ".strategy")

    return Paths(code, bin_dir, data, strategy)


def cli_cmd(paths, name):
    """Runnable command prefix for printed Next instructions."""
    if not _ctx_compat.IS_WINDOWS:
        return os.path.join(paths.bin_dir, name)
    shim = os.path.join(_ctx_compat.home_dir(), ".config", "z-agent", "bin", name + ".cmd")
    if os.path.isfile(shim):
        return "~/.config/z-agent/bin/" + name
    return "%s %s" % (sys.executable, os.path.join(paths.bin_dir, name))


def run_git(args, cwd=None, check=False, capture=True, env=None):
    """Run git with UTF-8 output decoding."""
    cmd = ["git"]
    if cwd:
        cmd += ["-C", cwd]
    cmd += list(args)
    return subprocess.run(
        cmd,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        encoding="utf-8",
        errors="replace",
        check=check,
        env=env,
    )


def git_repo_cmd(repo):
    """Build git prefix using --git-dir for bare repos to satisfy safe.bareRepository=explicit."""
    if os.path.exists(os.path.join(repo, ".git")):
        return ["git", "-C", repo]
    return ["git", "--git-dir=" + repo]


def run_git_repo(repo, args, capture=True, check=False, env=None):
    return subprocess.run(
        git_repo_cmd(repo) + list(args),
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.PIPE if capture else None,
        encoding="utf-8",
        errors="replace",
        check=check,
        env=env,
    )


def worktree_root(cwd=None):
    p = run_git(["rev-parse", "--show-toplevel"], cwd=cwd)
    if p.returncode != 0 or not p.stdout.strip():
        die("not inside a git worktree.")
    return os.path.normpath(p.stdout.strip())


def is_linked_worktree(cwd=None):
    """Return (is_linked, dubious_ownership_err)."""
    p = run_git(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"], cwd=cwd)
    if p.returncode != 0:
        env = dict(os.environ)
        env["LC_ALL"] = "C"
        p2 = run_git(["rev-parse", "--path-format=absolute", "--git-dir"], cwd=cwd, env=env)
        err = (p2.stderr or "").strip()
        if "dubious ownership" in err:
            return False, err
        return False, ""
    lines = p.stdout.splitlines()
    if len(lines) < 2:
        return False, ""
    return (not _ctx_compat.same_path(lines[0], lines[1])), ""


def main_repo(path):
    """Map any checkout or worktree to its main repository path, or None."""
    p = run_git(["rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=path)
    if p.returncode != 0:
        return None
    common = os.path.normpath(p.stdout.strip())
    if not common:
        return None
    if os.path.basename(common) == ".git":
        return os.path.dirname(common)
    return common


def path_workspace(path, ws_root):
    """Derive or match a workspace directory name from a filesystem path."""
    real = _ctx_compat.canon_path(path)
    home = _ctx_compat.canon_path(_ctx_compat.home_dir())
    real_k = _ctx_compat.path_key(real)
    home_k = _ctx_compat.path_key(home)
    home_prefix = home_k if home_k.endswith(os.sep) else home_k + os.sep

    if real_k == home_k:
        rel = ""
    elif real_k.startswith(home_prefix):
        rel = real[len(home.rstrip(os.sep)) + 1:].replace("\\", "/")
    else:
        rel = real.replace("\\", "/")
        if _ctx_compat.IS_WINDOWS and len(rel) >= 2 and rel[1] == ":":
            rel = rel[0] + rel[2:]
        rel = rel.lstrip("/")

    base = re.sub(r"[^A-Za-z0-9._-]", "_", rel.replace("/", "-")).lstrip(".")
    if not base:
        die("cannot derive workspace name; ~ and / cannot be workspaces: " + path)

    def owner(name):
        d = os.path.join(ws_root, name)
        if _ctx_compat.is_link(d) or not os.path.isfile(os.path.join(d, "workspace.json")):
            return None
        try:
            with open(os.path.join(d, "workspace.json"), encoding="utf-8-sig", errors="replace") as f:
                p = json.load(f).get("path", "")
        except (OSError, ValueError):
            return None
        return _ctx_compat.canon_path(p) if p else None

    names = sorted(os.listdir(ws_root)) if ws_root and os.path.isdir(ws_root) else []
    pat = re.compile(re.escape(base) + r"(-[0-9]+)?$")
    for name in names:
        if pat.match(name):
            own = owner(name)
            if own and _ctx_compat.same_path(own, real):
                return name
    # Treat directories without workspace.json and symlinks as occupied.
    n, name = 1, base
    while os.path.lexists(os.path.join(ws_root, name)):
        n += 1
        name = "%s-%d" % (base, n)
    return name


def ws_real(ws_root, name):
    """Resolve a symlinked workspace name to its real directory so git pathspecs work."""
    p = os.path.join(ws_root, name)
    if _ctx_compat.is_link(p):
        return os.path.basename(_ctx_compat.canon_path(p))
    return name


def workspace_name(repo_path, ws_root):
    repo = main_repo(repo_path)
    if not repo:
        return None
    name = path_workspace(repo, ws_root)
    return ws_real(ws_root, name)


def workspace_get(ws_root, ws, key):
    path = os.path.join(ws_root, ws, "workspace.json")
    if not os.path.isfile(path):
        return ""
    try:
        with open(path, encoding="utf-8-sig", errors="replace") as f:
            val = json.load(f).get(key, "")
        return "" if val is None else str(val)
    except (OSError, ValueError):
        return ""


def fm_get(path, key):
    """Read a scalar frontmatter value from path, or '' if missing."""
    try:
        with open(path, encoding="utf-8-sig", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return ""
    if not lines or lines[0].strip() != "---":
        return ""
    prefix = key + ":"
    for line in lines[1:]:
        if line.strip() == "---":
            return ""
        if line.startswith(prefix):
            return _ctx_strategy._scalar(line[len(prefix):])
    return ""


def fm_set(path, key, value, data):
    """Update one frontmatter key atomically under the HANDOFF lock."""
    _ctx_handoff.lock(data)
    try:
        bom, raw = _ctx_handoff.read_raw(path)
        lines = raw.splitlines(True)
        if not lines or lines[0].strip() != "---":
            die("missing frontmatter: " + path)
        for i, line in enumerate(lines[1:], start=1):
            if line.strip() == "---":
                die("key not found: " + key)
            if line.startswith(key + ":"):
                eol = "\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
                lines[i] = "%s: %s%s" % (key, value, eol)
                break
        else:
            die("unclosed frontmatter: " + path)
        _ctx_handoff.write(path, bom + "".join(lines))
    finally:
        _ctx_handoff.unlock()


def has_git_identity(data):
    for var in ("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"):
        p = run_git(["-c", "user.useConfigOnly=true", "var", var], cwd=data)
        if p.returncode != 0:
            return False
    return True


def require_git_identity(data):
    if not has_git_identity(data):
        die(
            "git user.name / user.email is not configured, so commits cannot be created.\n"
            "  Ask the user for their name, email, and scope (this repo only / global), configure them, and retry.\n"
            "    this repo: git -C %s config user.name '<name>' && git -C %s config user.email '<email>'\n"
            "    global   : git config --global user.name '<name>' && git config --global user.email '<email>'"
            % (data, data)
        )


def hooks_path(paths):
    """Use relative .githooks when code and data share one repo so moving the clone keeps hooks working."""
    if _ctx_compat.same_path(paths.data, paths.code):
        return ".githooks"
    p = os.path.join(paths.code, ".githooks")
    return p.replace("\\", "/") if _ctx_compat.IS_WINDOWS else p


def pending_path(data, ws, name):
    return os.path.join(data, ".git", "ctx-pending", ws, name)


def hooks_state(paths):
    """Return ok, unset, stale (another or moved clone's .githooks), or custom."""
    want = hooks_path(paths)
    p = run_git(["config", "core.hooksPath"], cwd=paths.data)
    cur = p.stdout.strip() if p.returncode == 0 else ""
    if cur == want:
        return "ok"
    if not cur:
        return "unset"
    if cur == "~" or cur.startswith("~/") or (_ctx_compat.IS_WINDOWS and cur.startswith("~\\")):
        cur_path = _ctx_compat.expand_user(cur)
    elif os.path.isabs(cur):
        cur_path = cur
    else:
        cur_path = os.path.join(paths.data, cur)
    want_path = os.path.join(paths.code, ".githooks")
    if os.path.isdir(cur_path) and os.path.isdir(want_path) and _ctx_compat.same_path(cur_path, want_path):
        return "ok"
    p_loc = run_git(["config", "--local", "core.hooksPath"], cwd=paths.data)
    local_cur = p_loc.stdout.strip() if p_loc.returncode == 0 else ""
    if local_cur and local_cur == cur:
        norm_loc = local_cur.replace("\\", "/")
        if norm_loc == ".githooks" or norm_loc.endswith("/.githooks"):
            if not os.path.exists(cur_path) or os.path.isfile(os.path.join(os.path.dirname(cur_path), "bin", "ctx-init")):
                return "stale"
    return "custom"


def excludes_wired(data):
    ex = os.path.join(data, ".git", "info", "exclude")
    if not os.path.isfile(ex):
        return False
    try:
        with open(ex, encoding="utf-8", errors="replace") as f:
            lines = set(f.read().splitlines())
    except OSError:
        return False
    return all(pat in lines for pat in DATA_EXCLUDES)


def wire_excludes(data):
    ex = os.path.join(data, ".git", "info", "exclude")
    os.makedirs(os.path.dirname(ex), exist_ok=True)
    content = ""
    if os.path.isfile(ex):
        with open(ex, encoding="utf-8", errors="replace") as f:
            content = f.read()
    lines = set(content.splitlines())
    missing = [pat for pat in DATA_EXCLUDES if pat not in lines]
    if not missing:
        return
    with open(ex, "a", encoding="utf-8", newline="\n") as f:
        if content and not content.endswith("\n"):
            f.write("\n")
        for pat in missing:
            f.write(pat + "\n")


def data_wired(paths):
    return hooks_state(paths) == "ok" and excludes_wired(paths.data)


def wire_data_repo(paths):
    if hooks_state(paths) in ("unset", "stale"):
        run_git(["config", "core.hooksPath", hooks_path(paths)], cwd=paths.data, check=True)
    wire_excludes(paths.data)


def standalone_remote(paths):
    if not _ctx_compat.same_path(paths.data, paths.code) or not os.path.exists(os.path.join(paths.data, ".git")):
        return ""
    p = run_git(["remote"], cwd=paths.data)
    if p.returncode != 0:
        return ""
    remotes = [r.strip() for r in p.stdout.splitlines() if r.strip()]
    if not remotes:
        return ""
    first = "origin" if "origin" in remotes else remotes[0]
    pu = run_git(["remote", "get-url", first], cwd=paths.data)
    url = pu.stdout.strip() if pu.returncode == 0 else ""
    url_part = " (%s)" % url if url else ""
    if len(remotes) > 1:
        return "%s%s (+%d more)" % (first, url_part, len(remotes) - 1)
    return "%s%s" % (first, url_part)


def warn_standalone_remote(paths):
    if os.environ.get("CTX_NO_STANDALONE_WARN"):
        return
    remote = standalone_remote(paths)
    if not remote:
        return
    sys.stderr.write(
        "ctx: warning: context is stored in the code repo (%s), which has git remote %s. "
        "Private context commits could be pushed there. Separate it with: %s/ctx-setup --context <path>\n"
        % (paths.code, remote, paths.bin_dir)
    )


def _remove_quiet(path):
    try:
        os.unlink(path)
        return True
    except OSError:
        return False


def _index_lock_matches_marker(index_lock, m_mtime):
    try:
        l_mtime = os.stat(index_lock).st_mtime
    except OSError:
        return False
    return (m_mtime - 2.0) <= l_mtime <= (m_mtime + 60.0)


def _read_marker_pid(marker):
    try:
        with open(marker, encoding="utf-8", errors="replace") as mf:
            for line in mf:
                if line.startswith("git_pid="):
                    return int(line.split("=", 1)[1].strip())
    except (OSError, ValueError):
        pass
    return 0


def recover_ctx_index_lock(git_dir, root, lock_wait=2.0):
    """Recover a stale index.lock left by an interrupted marked git command.

    Returns an error message if the recorded git process is still alive after lock_wait, else None.
    """
    marker = os.path.join(git_dir, "ctx-git.in-progress")
    index_lock = os.path.join(git_dir, "index.lock")
    if not os.path.exists(marker):
        return None
    try:
        m_mtime = os.stat(marker).st_mtime
    except OSError:
        return None
    git_pid = _read_marker_pid(marker)
    if git_pid:
        end = time.time() + lock_wait
        while _ctx_compat.pid_alive(git_pid):
            if time.time() >= end:
                return "git process %d from a previous ctx commit is still running in %s. Retry shortly." % (git_pid, root)
            time.sleep(0.1)
    elif os.path.exists(index_lock):
        end = time.time() + min(lock_wait, 0.5)
        while os.path.exists(index_lock) and time.time() < end:
            time.sleep(0.1)
    if os.path.exists(index_lock) and _index_lock_matches_marker(index_lock, m_mtime):
        if _remove_quiet(index_lock):
            sys.stderr.write("ctx: removed stale index.lock from an interrupted ctx commit\n")
    if git_pid:
        _remove_quiet(os.path.join(git_dir, "next-index-%d.lock" % git_pid))
    _remove_quiet(marker)
    return None


def wait_foreign_index_lock(git_dir, root, lock_wait=2.0):
    """Wait briefly for an unmarked index.lock; return an error message if it remains."""
    index_lock = os.path.join(git_dir, "index.lock")
    if not os.path.exists(index_lock):
        return None
    end = time.time() + lock_wait
    while os.path.exists(index_lock) and time.time() < end:
        time.sleep(0.1)
    if os.path.exists(index_lock):
        return (
            "%s exists (not from an interrupted ctx commit).\n"
            "  Another git process may be running in %s. Wait for it to finish, or if no git process is running, remove the stale lock and retry:\n"
            "    rm -f %s" % (index_lock, root, index_lock)
        )
    return None


def run_git_marked(git_dir, root, args, check=True, env=None, capture=False, timeout=None):
    """Run git while recording its PID in ctx-git.in-progress for stale index.lock recovery."""
    marker = os.path.join(git_dir, "ctx-git.in-progress")
    index_lock = os.path.join(git_dir, "index.lock")
    cmd = ["git", "-C", root] + list(args)
    with open(marker, "w", encoding="utf-8", newline="\n") as mf:
        mf.write("parent=%d\n" % os.getpid())
    popen_kw = {"env": env}
    if capture:
        popen_kw["stdout"] = subprocess.PIPE
        popen_kw["stderr"] = subprocess.PIPE
    if timeout is not None:
        popen_kw.update(_ctx_compat.popen_group_kwargs())
    try:
        p = subprocess.Popen(cmd, **popen_kw)
    except OSError:
        _remove_quiet(marker)
        raise
    with open(marker, "w", encoding="utf-8", newline="\n") as mf:
        mf.write("parent=%d\ngit_pid=%d\n" % (os.getpid(), p.pid))
    m_mtime = os.stat(marker).st_mtime
    out, err = b"", b""
    try:
        if capture:
            out, err = p.communicate(timeout=timeout)
        else:
            p.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        _ctx_compat.terminate_tree(p)
        if capture:
            try:
                out, err = p.communicate(timeout=2)
            except subprocess.TimeoutExpired:
                out, err = b"", b""
        if _index_lock_matches_marker(index_lock, m_mtime):
            _remove_quiet(index_lock)
        _remove_quiet(os.path.join(git_dir, "next-index-%d.lock" % p.pid))
        _remove_quiet(marker)
        raise
    rc = p.returncode
    # Clean up lock files left if our child git died abnormally.
    if rc < 0 or (_ctx_compat.IS_WINDOWS and rc != 0 and os.path.exists(index_lock)):
        if _index_lock_matches_marker(index_lock, m_mtime):
            _remove_quiet(index_lock)
        _remove_quiet(os.path.join(git_dir, "next-index-%d.lock" % p.pid))
    _remove_quiet(marker)
    if capture:
        stdout = out.decode("utf-8", "replace")
        stderr = err.decode("utf-8", "replace")
        res = subprocess.CompletedProcess(cmd, rc, stdout, stderr)
        if check and rc != 0:
            raise subprocess.CalledProcessError(rc, cmd, output=stdout, stderr=stderr)
        return res
    if check and rc != 0:
        raise subprocess.CalledProcessError(rc, cmd)
    return rc


def git_commit_scoped(paths, scope, msg, extra_paths=()):
    """Stage and commit only scope (plus extra_paths) under .git/ctx.lock with literal pathspecs."""
    root = paths.data
    git_dir = os.path.join(root, ".git")
    if not os.path.isdir(git_dir):
        die("%s is not a git repo." % root)
    require_git_identity(root)
    warn_standalone_remote(paths)

    norm_scope = scope.replace("\\", "/")
    scopes = [":(literal)" + p.replace("\\", "/") for p in [norm_scope] + list(extra_paths)]
    git = ["git", "-C", root]
    try:
        lock_wait = float(os.environ.get("CTX_INDEX_LOCK_WAIT", "2"))
        if lock_wait < 0:
            lock_wait = 2.0
    except ValueError:
        lock_wait = 2.0

    def run_git_locked(args, check=True):
        return run_git_marked(git_dir, root, args, check=check)

    lock_file = os.path.join(git_dir, "ctx.lock")
    try:
        fh = _ctx_compat.acquire_lock(lock_file, timeout=30.0, poll=0.2)
    except TimeoutError:
        die(
            "another ctx command has held the lock for over 30s (%s).\n"
            "  Another worktree session may be saving. Retry shortly, and report to the user if it persists."
            % lock_file
        )
    try:
        err = recover_ctx_index_lock(git_dir, root, lock_wait=lock_wait)
        if err:
            die(err)
        st = subprocess.run(
            git + ["--no-optional-locks", "status", "--porcelain", "--"] + scopes,
            check=True, stdout=subprocess.PIPE, encoding="utf-8", errors="replace",
        ).stdout
        if not st.strip():
            print("ctx-save: no changes (%s)" % norm_scope)
            return False
        err = wait_foreign_index_lock(git_dir, root, lock_wait=lock_wait)
        if err:
            die(err)
        committed = False
        try:
            run_git_locked(["add", "-A", "--"] + scopes)
            diff = subprocess.run(git + ["diff", "--cached", "--quiet", "--"] + scopes)
            if diff.returncode == 0:
                print("ctx-save: no changes (%s)" % norm_scope)
            elif diff.returncode == 1:
                run_git_locked(["commit", "-q", "-m", msg, "--"] + scopes)
                committed = True
            else:
                raise subprocess.CalledProcessError(diff.returncode, diff.args)
        except subprocess.CalledProcessError:
            run_git_locked(["reset", "-q", "--"] + scopes, check=False)
            raise
        if committed:
            head = subprocess.run(
                git + ["log", "-1", "--format=%h %s"],
                check=True, stdout=subprocess.PIPE, encoding="utf-8", errors="replace",
            ).stdout
            print("ctx-save: " + head.strip())
        return committed
    except subprocess.CalledProcessError as e:
        sys.exit(e.returncode)
    finally:
        _ctx_compat.release_lock(fh)


def check_big_files(data, rel, label):
    """Stop before a move when uncommitted files under rel exceed the 5MB commit limit."""
    norm_rel = rel.replace("\\", "/")
    p = subprocess.run(
        ["git", "-C", data, "--no-optional-locks", "status", "--porcelain", "-z", "-uall", "--", ":(literal)" + norm_rel],
        stdout=subprocess.PIPE,
    )
    if p.returncode != 0:
        sys.exit(p.returncode)
    recs = p.stdout.split(b"\0")
    big = []
    i = 0
    while i < len(recs):
        rec, i = recs[i], i + 1
        if len(rec) < 4:
            continue
        if rec[:1] in (b"R", b"C") or rec[1:2] in (b"R", b"C"):
            i += 1
        rel_str = rec[3:].decode("utf-8", "surrogateescape" if not _ctx_compat.IS_WINDOWS else "replace")
        full = os.path.join(data, rel_str)
        if os.path.isfile(full) and os.path.getsize(full) > 5 * 1024 * 1024:
            big.append(rec[3:].decode("utf-8", "replace"))
    if big:
        die(
            "files over the 5MB commit limit would go into the %s commit. "
            "Move them out of the context (workfiles/ is committed too; keep only a summary or compressed copy), then retry.\n%s"
            % (label, "\n".join("  " + b for b in big))
        )


def ws_files(data, ws):
    """Return workspace top-level files that git tracks or would add."""
    prefix = "workspaces/%s/" % ws
    p = subprocess.run(
        ["git", "-C", data, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ":(literal)" + prefix],
        stdout=subprocess.PIPE,
    )
    if p.returncode != 0:
        return []
    out = []
    for raw in p.stdout.split(b"\0"):
        if not raw:
            continue
        s = raw.decode("utf-8", "replace")
        if s.startswith(prefix) and "/" not in s[len(prefix):]:
            out.append(s)
    return out


def is_kept_name(name, base):
    prefix = base + "-"
    if not name.startswith(prefix):
        return False
    tail = name[len(prefix):]
    return tail.isdigit() and not tail.startswith("0") and int(tail) >= 2


def is_ascii_id(name):
    return bool(_ASCII_ID_RE.fullmatch(name or ""))


def _check_topic_portable(name, raw=""):
    label = raw or name
    hint = " (normalized to %s)" % name if raw and name != raw else ""
    if name.endswith("."):
        die("topic name cannot end with a dot: %s%s" % (label, hint))
    if _WIN_RESERVED_RE.fullmatch(name.split(".", 1)[0].upper()):
        die("topic name cannot use a Windows reserved device name: %s%s" % (label, hint))


def check_topic(name):
    if not is_ascii_id(name):
        die("topic name must use ASCII letters, digits, ._- and start with a letter or digit: %s" % name)
    _check_topic_portable(name)


def normalize_topic(raw):
    if not raw:
        die("topic name is required.")
    if is_ascii_id(raw):
        _check_topic_portable(raw)
        return raw
    if any(ord(c) < 0x20 or ord(c) >= 0x7f for c in raw):
        shown = raw if raw.isprintable() else repr(raw)
        die("topic name must use printable ASCII characters (non-ASCII and control characters are not allowed): " + shown)
    # Strip only leading disallowed chars so ../x, -x, and _archive stay rejected.
    s = re.sub(r"^[^A-Za-z0-9._-]+", "", raw)
    s = re.sub(r"[^A-Za-z0-9._]+", lambda m: "-" if m.group(0).strip("-") else m.group(0), s)
    s = s.rstrip("-")
    if not s:
        die("topic name has no usable characters after normalization: " + raw)
    if not _ASCII_ID_RE.fullmatch(s):
        hint = " (normalized to %s)" % s if s != raw else ""
        die("topic name must start with an ASCII letter or digit: %s%s" % (raw, hint))
    _check_topic_portable(s, raw)
    return s


def take_topic(argv):
    """Extract --topic <name> from argv, returning (topic, remaining_args)."""
    topic = ""
    rest = []
    i = 0
    while i < len(argv):
        if argv[i] == "--topic":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--topic requires a topic name.")
            topic = argv[i + 1]
            i += 2
        else:
            rest.append(argv[i])
            i += 1
    return topic, rest


def session_id():
    a = os.environ.get("ANTIGRAVITY_CONVERSATION_ID", "")
    c = os.environ.get("CODEX_THREAD_ID", "")
    k = os.environ.get("CLAUDE_CODE_SESSION_ID", "")
    val = ""
    for x in (a, c, k):
        if not x:
            continue
        if val and x != val:
            die(
                "conflicting session ID environment variables "
                "(ANTIGRAVITY_CONVERSATION_ID=%s, CODEX_THREAD_ID=%s, CLAUDE_CODE_SESSION_ID=%s).\n"
                "  Unset variables that do not belong to this tool and retry." % (a, c, k)
            )
        val = x
    return val


def no_topic_file(sid):
    return os.path.join(_ctx_compat.home_dir(), ".local", "state", "z-agent", "no-topic", sid)


def match_handoff(handoff_path, wt, real, host, cur_branch):
    """Return (matched_worktree, matched_branch) or None for missing files and dir-mode topics."""
    if not os.path.isfile(handoff_path):
        return None
    try:
        with open(handoff_path, encoding="utf-8-sig", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError:
        return None
    if not lines or lines[0].strip() != "---":
        return None
    in_wt = False
    branch = ""
    match_wt = False
    for line in lines[1:]:
        trim = line.strip()
        if trim == "---":
            break
        if line.startswith("topic:"):
            if _ctx_strategy._scalar(line[len("topic:"):]):
                return None
            in_wt = False
        elif line.startswith("branch:"):
            branch = _ctx_strategy._scalar(line[len("branch:"):])
            in_wt = False
        elif line.startswith("worktrees:"):
            in_wt = True
        elif line[:1].isspace():
            if in_wt and not match_wt and trim.startswith("- "):
                item = _ctx_strategy._scalar(trim[2:])
                if ": " in item:
                    h, p = item.split(": ", 1)
                    if h == host:
                        p_exp = _ctx_compat.expand_user(p.strip())
                        if _ctx_compat.same_path(p_exp, wt) or _ctx_compat.same_path(p_exp, real):
                            match_wt = True
        elif trim and not trim.startswith("#"):
            in_wt = False
    match_branch = bool(cur_branch and branch == cur_branch)
    return match_wt, match_branch


def free_name(parent_dir, base):
    n, name = 1, base
    while os.path.lexists(os.path.join(parent_dir, name)):
        n += 1
        name = "%s-%d" % (base, n)
    return name


def same_name_kind(ctx_dir, data, checkout):
    """Classify an existing entry occupying a new worktree's name."""
    if not os.path.lexists(ctx_dir):
        return ""
    ws = os.path.basename(os.path.dirname(ctx_dir))
    name = os.path.basename(ctx_dir)
    pf = pending_path(data, ws, name)
    handoff = os.path.join(ctx_dir, "HANDOFF.md")
    if not os.path.isfile(handoff):
        return "other"
    if fm_get(handoff, "topic"):
        return "topic"
    if os.path.isfile(pf):
        try:
            with open(pf, encoding="utf-8", errors="replace") as f:
                if _ctx_compat.same_path(f.read().strip(), checkout):
                    return "resume"
        except OSError:
            pass
    return "worktree"


def matching_archives(ws_dir, base, checkout):
    """Return archive dirs matching checkout by worktrees entry or branch."""
    arch_root = os.path.join(ws_dir, "_archive")
    if not os.path.isdir(arch_root):
        return []
    candidates = []
    for name in sorted(os.listdir(arch_root)):
        if name == base or name.startswith(base + "-"):
            d = os.path.join(arch_root, name)
            if os.path.isfile(os.path.join(d, "HANDOFF.md")):
                candidates.append(d)
    if not candidates:
        return []
    host = _ctx_compat.host_name()
    real = _ctx_compat.canon_path(checkout)
    p = run_git(["symbolic-ref", "--short", "-q", "HEAD"], cwd=checkout)
    cur = p.stdout.strip() if p.returncode == 0 else ""
    out = []
    for d in candidates:
        m = match_handoff(os.path.join(d, "HANDOFF.md"), checkout, real, host, cur)
        if m and (m[0] or m[1]):
            out.append(d)
    return out


def dir_root(cwd=None):
    """Target directory for dir mode (repo root for git, cwd otherwise)."""
    p = run_git(["rev-parse", "--show-toplevel"], cwd=cwd)
    if p.returncode == 0 and p.stdout.strip():
        return os.path.normpath(p.stdout.strip())
    p2 = run_git(["rev-parse", "--path-format=absolute", "--git-dir"], cwd=cwd)
    if p2.returncode == 0:
        die("git directory without a working tree (bare repo or inside .git): %s" % (cwd or os.getcwd()))
    return _ctx_compat.canon_path(cwd or os.getcwd())


def _read_topic_front(handoff_path):
    with open(handoff_path, encoding="utf-8-sig", errors="replace") as f:
        lines = f.read().splitlines()
    topic, updated, sessions, body = "", "", [], len(lines)
    if not lines or lines[0].strip() != "---":
        return topic, sessions, updated, lines
    end = len(lines)
    for i, line in enumerate(lines[1:], start=1):
        if line.strip() == "---":
            end = i
            body = i + 1
            break
    fm_lines = lines[1:end]
    _, sessions, _, _ = _ctx_handoff.parse_sessions(fm_lines)
    for line in fm_lines:
        if line.startswith("topic:"):
            topic = _ctx_strategy._scalar(line[len("topic:"):])
        elif line.startswith("updated:"):
            updated = _ctx_strategy._scalar(line[len("updated:"):])
    return topic, sessions, updated, lines[body:]


def load_topics(ws_dir):
    """Return list of (name, sessions, updated, body) for dir-mode topics in ws_dir."""
    topics = []
    if not os.path.isdir(ws_dir):
        return topics
    for name in sorted(os.listdir(ws_dir)):
        h = os.path.join(ws_dir, name, "HANDOFF.md")
        if os.path.isfile(h):
            topic, sessions, updated, body = _read_topic_front(h)
            if topic:
                topics.append((name, sessions, updated, body))
    return topics


def topic_list(ws_dir):
    return [t[0] for t in load_topics(ws_dir)]


def topic_table(ws_dir, sid):
    """Return rows of (name, updated, is_bound, first_sentence) sorted newest first."""
    topics = load_topics(ws_dir)
    rows = []
    for name, sessions, updated, body in sorted(topics, key=lambda t: t[2], reverse=True):
        rows.append((name, updated or "?", bool(sid and sid in sessions), _ctx_handoff.first_sentence(body)))
    return rows


def topic_pick(ws_dir, want, sid):
    """Resolve topic for ctx-start: return (chosen_or_empty, old_bound_if_switching)."""
    topics = load_topics(ws_dir)
    names = [t[0] for t in topics]
    listing = "\n  topics: " + (", ".join(names) or "(none)")
    if want and want not in names:
        if os.path.isfile(os.path.join(ws_dir, want, "HANDOFF.md")):
            die("%s is a worktree context, not a topic: %s" % (want, os.path.join(ws_dir, want)))
        die("topic %s does not exist: %s%s" % (want, os.path.join(ws_dir, want), listing))
    bound = [t[0] for t in topics if sid and sid in t[1]]
    if want and len(bound) == 1 and bound[0] != want:
        return want, bound[0]
    if not want and len(bound) == 1:
        want = bound[0]
    return want, ""


def topic_find(ws_dir, want, sid):
    """Resolve topic for regular ctx-* commands, dying on ambiguity or mismatch."""
    topics = load_topics(ws_dir)
    names = [t[0] for t in topics]
    listing = "\n  topics: " + (", ".join(names) or "(none)")
    if want and want not in names:
        if os.path.isfile(os.path.join(ws_dir, want, "HANDOFF.md")):
            die("%s is a worktree context, not a topic: %s" % (want, os.path.join(ws_dir, want)))
        die("topic %s does not exist: %s%s" % (want, os.path.join(ws_dir, want), listing))
    bound = [t[0] for t in topics if sid and sid in t[1]]
    if len(bound) > 1:
        die("session ID %s is bound to multiple topics: %s. Ask the user which topic to use." % (sid, ", ".join(bound)))
    if want and bound and bound[0] != want:
        die(
            "session ID %s is bound to topic %s, but --topic %s was passed. Confirm with the user which one is right."
            % (sid, bound[0], want)
        )
    if want or bound or len(names) == 1:
        return want or (bound or names)[0]
    why = "session ID %s is not bound to any topic" % sid if sid else "no session ID"
    die("cannot determine topic (%s, %d topics). Pass --topic or ask the user.%s" % (why, len(names), listing))


def find_ancestors(paths, mode, start_dir, cur_dir, ws="", bin_arg="", topic="", main_branch="", raw_topic=""):
    """Check strict ancestors of start_dir for active bindings. Prints prompt/warning and returns True if found."""
    ws_root_real = _ctx_compat.canon_path(paths.ws_root)
    cur_real = _ctx_compat.canon_path(cur_dir)
    links = _ctx_links.load_links_quiet()
    if not links:
        return False

    by_key = {_ctx_compat.path_key(k): v for k, v in links.items()} if _ctx_compat.IS_WINDOWS else links

    def offset(anc):
        return "./" + _ctx_compat.posix_relpath(cur_real, anc)

    def read_topics(ws_dir):
        out = []
        for name in sorted(os.listdir(ws_dir)):
            h = os.path.join(ws_dir, name, "HANDOFF.md")
            if not os.path.isfile(h):
                continue
            t = fm_get(h, "topic")
            if t:
                out.append((name, fm_get(h, "updated")))
        return sorted(out, key=lambda x: x[1], reverse=True)

    found = []
    p = _ctx_compat.canon_path(start_dir)
    while True:
        parent = os.path.dirname(p)
        if parent == p:
            break
        p = parent
        entry = by_key.get(_ctx_compat.path_key(p) if _ctx_compat.IS_WINDOWS else p)
        if not entry or not _ctx_links.is_live(p, entry) or not os.path.isdir(entry["target"]):
            continue
        target = _ctx_compat.canon_path(entry["target"])
        if entry["mode"] == "worktree" and os.path.isfile(os.path.join(target, "HANDOFF.md")):
            kind = "worktree"
        elif entry["mode"] == "dir" and (
            os.path.isfile(os.path.join(target, "workspace.json"))
            or _ctx_compat.same_path(os.path.dirname(target), ws_root_real)
        ):
            kind = "dir mode"
        else:
            continue
        if mode == "on" and kind != "dir mode":
            continue
        found.append((p, kind, target))

    if not found:
        return False

    nearest = found[0][0]
    cur_label = "%s (%s)" % (offset(nearest), _ctx_compat.short_path(cur_real))
    if mode == "warn":
        print("ctx-start: warning (ancestor context exists, not attached)")
        print("Current directory: " + cur_label)
        print("Ancestor context(s) found (this session is NOT attached):")
        for anc, kind, _ in found:
            print("  - %s (%s, offset %s)" % (_ctx_compat.short_path(anc), kind, offset(anc)))
        print(
            "Not attaching automatically. Restart in an ancestor directory to use its context, "
            "or run /z-ctx-on here to create a separate workspace."
        )
        return True
    if mode == "on":
        cmd = "%s --on --topic %s --nested" % (cli_cmd(paths, "ctx-init"), topic)
        if main_branch:
            cmd += " --main-branch " + main_branch
        anc_paths = ", ".join(_ctx_compat.short_path(anc) for anc, _, _ in found)
        noun = "the ancestor directory" if len(found) == 1 else "that ancestor directory"
        print("ctx-init: confirm nested workspace (%s, ancestor dir-mode context exists)" % ws)
        print("Current directory: " + cur_label)
        if raw_topic and raw_topic != topic:
            print("Topic: %s (normalized from %s)" % (topic, raw_topic))
        print("Ancestor dir-mode context(s) found (nothing was written):")
        for anc, _, target in found:
            print("  %s (current dir is %s):" % (_ctx_compat.short_path(anc), offset(anc)))
            topics = read_topics(target)
            if topics:
                width = max(len(t[0]) for t in topics)
                for tname, updated in topics:
                    print("    - %s  (updated %s)" % (tname.ljust(width), updated or "?"))
            else:
                print("    - (no active topics)")
        print("Next: ask the user to choose one of the three options below.")
        print("  1. (Recommended) Create a new workspace and topic here (%s): run %s" % (_ctx_compat.short_path(cur_real), cmd))
        print("  2. Use an ancestor directory's workspace: run nothing, tell the user to restart the agent in %s (%s), and cancel." % (noun, anc_paths))
        print("  3. Cancel: run nothing.")
        return True
    raise ValueError("unknown ancestor mode: %s" % mode)


class Resolved(object):
    """Result of resolving a worktree, dir-mode context, or workspace."""

    def __init__(self, paths):
        self.paths = paths
        self.mode = ""          # "worktree" or "dir"
        self.ws = ""
        self.ws_dir = ""
        self.branch_dir = ""
        self.ctx_dir = ""
        self.topic = ""
        self.worktree = ""
        self.main_repo = ""
        self.root = ""          # dir-mode root
        self.is_git = False
        self.checkout = ""      # git checkout path (worktree or git dir-mode root), or ""


def resolve_worktree(paths, cwd=None):
    """Resolve a linked git worktree into a Resolved object."""
    here = cwd or os.getcwd()
    p = run_git(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-toplevel"], cwd=here)
    lines = p.stdout.splitlines() if p.returncode == 0 else []
    if len(lines) < 3 or _ctx_compat.same_path(lines[0], lines[1]):
        die("not a linked worktree: %s\n  agent-context is only used in git worktrees." % here)
    common = os.path.normpath(lines[1])
    wt = os.path.normpath(lines[2])
    mrepo = os.path.dirname(common) if os.path.basename(common) == ".git" else common

    ws = ws_real(paths.ws_root, path_workspace(mrepo, paths.ws_root))
    base = os.path.basename(wt)
    branch_dir = base
    ws_dir = os.path.join(paths.ws_root, ws)

    entry = _ctx_links.get_binding(wt, mode="worktree")
    t = entry["target"] if entry else ""
    if t:
        t_clean = t.rstrip("/\\")
        n = os.path.basename(t_clean)
        if is_kept_name(n, base):
            parent = os.path.dirname(t_clean)
            if os.path.isdir(parent):
                if os.path.isdir(ws_dir) and _ctx_compat.same_path(parent, ws_dir):
                    branch_dir = n
                elif not os.path.isdir(t_clean):
                    die(
                        "broken binding for %s points to %s (%s), which does not match workspace %s.\n"
                        "  Leaving it untouched instead of redirecting to %s.\n"
                        "  Run ctx-init --prune and ctx-start again if you want to reattach."
                        % (wt, t_clean, n, ws, base)
                    )
            else:
                pws = os.path.basename(parent)
                if pws == ws:
                    branch_dir = n
                else:
                    die(
                        "broken binding for %s points to %s (%s), which does not match workspace %s.\n"
                        "  Leaving it untouched instead of redirecting to %s.\n"
                        "  Run ctx-init --prune and ctx-start again if you want to reattach."
                        % (wt, t_clean, n, ws, base)
                    )
    elif os.path.isdir(ws_dir):
        # Resume this checkout's unfinished bootstrap before scoring kept HANDOFFs.
        best = ""
        for dn in sorted(os.listdir(ws_dir)):
            if dn != base and not is_kept_name(dn, base):
                continue
            d = os.path.join(ws_dir, dn)
            h = os.path.join(d, "HANDOFF.md")
            pf = pending_path(paths.data, ws, dn)
            if not (os.path.isfile(h) and os.path.isfile(pf)):
                continue
            if fm_get(h, "topic"):
                continue
            try:
                with open(pf, encoding="utf-8", errors="replace") as f:
                    if _ctx_compat.same_path(f.read().strip(), wt):
                        best = dn
                        break
            except OSError:
                pass
        if best:
            branch_dir = best
        else:
            kept_names = [
                dn for dn in sorted(os.listdir(ws_dir))
                if is_kept_name(dn, base) and os.path.isfile(os.path.join(ws_dir, dn, "HANDOFF.md"))
            ]
            if kept_names:
                host = _ctx_compat.host_name()
                real = _ctx_compat.canon_path(wt)
                cp = run_git(["symbolic-ref", "--short", "-q", "HEAD"], cwd=wt)
                cur = cp.stdout.strip() if cp.returncode == 0 else ""
                best_score, best_num = 0, 0
                for dn in ([base] if os.path.isfile(os.path.join(ws_dir, base, "HANDOFF.md")) else []) + kept_names:
                    if os.path.isfile(pending_path(paths.data, ws, dn)):
                        continue
                    num = 0 if dn == base else int(dn[len(base) + 1:])
                    m = match_handoff(os.path.join(ws_dir, dn, "HANDOFF.md"), wt, real, host, cur)
                    if not m:
                        continue
                    score = (2 if m[0] else 0) + (1 if m[1] else 0)
                    if score > best_score or (score == best_score and score > 0 and num > best_num):
                        best, best_score, best_num = dn, score, num
                if best:
                    branch_dir = best

    res = Resolved(paths)
    res.mode = "worktree"
    res.ws = ws
    res.ws_dir = ws_dir
    res.branch_dir = branch_dir
    res.ctx_dir = os.path.join(ws_dir, branch_dir)
    res.worktree = wt
    res.main_repo = mrepo
    res.checkout = wt
    res.is_git = True
    return res


def resolve_dir(paths, cwd=None):
    """Resolve a non-worktree directory's root and workspace."""
    root = dir_root(cwd)
    p = run_git(["rev-parse", "--path-format=absolute", "--git-dir"], cwd=root)
    is_git = p.returncode == 0
    if is_git:
        ws = workspace_name(root, paths.ws_root)
        if not ws:
            die("cannot determine git workspace for: %s" % root)
    else:
        ws = ws_real(paths.ws_root, path_workspace(root, paths.ws_root))
    res = Resolved(paths)
    res.mode = "dir"
    res.root = root
    res.is_git = is_git
    res.ws = ws
    res.ws_dir = os.path.join(paths.ws_root, ws)
    res.checkout = root if is_git else ""
    return res


def resolve_dir_on(paths, target="", dubious="", cwd=None):
    """Resolve an enabled dir-mode directory only when its local binding points to its own workspace."""
    here = cwd or os.getcwd()
    if dubious:
        die("git refused repository due to dubious ownership: %s\n%s" % (here, dubious))
    root = dir_root(here)
    if not target:
        entry = _ctx_links.get_binding(root, mode="dir")
        target = entry["target"] if entry else ""
    if not target:
        die("not a linked worktree: %s\n  agent-context is only used in git worktrees and user-enabled directories." % here)
    res = resolve_dir(paths, cwd=here)
    if not (os.path.isdir(res.ws_dir) and os.path.isdir(target) and _ctx_compat.same_path(target, res.ws_dir)):
        die(
            "%s dir-mode binding does not point to this directory's workspace.\n"
            "  binding %s, workspace %s. Notify the user." % (res.root, target, res.ws_dir)
        )
    return res


def resolve_ctx(paths, topic_arg="", cwd=None):
    """Resolve the active context (linked worktree or dir-mode topic)."""
    here = cwd or os.getcwd()
    linked, dubious = is_linked_worktree(here)
    if linked:
        if topic_arg:
            die("worktrees do not use topics (--topic %s): %s" % (topic_arg, here))
        return resolve_worktree(paths, cwd=here)
    res = resolve_dir_on(paths, dubious=dubious, cwd=here)
    if topic_arg:
        topic_arg = normalize_topic(topic_arg)
    sid = session_id()
    if sid and os.path.exists(no_topic_file(sid)):
        die(
            "session %s chose to proceed without a topic, so agent-context is off for this session.\n"
            "  To attach it, run ctx-start --session %s --topic <topic>." % (sid, sid)
        )
    topic = topic_find(res.ws_dir, topic_arg, sid)
    res.topic = topic
    res.branch_dir = topic
    res.ctx_dir = os.path.join(res.ws_dir, topic)
    return res


def resolve_ws(paths, topic_arg="", cwd=None):
    """Resolve workspace for linked worktrees, dir mode, or git checkouts with an existing workspace."""
    here = cwd or os.getcwd()
    linked, dubious = is_linked_worktree(here)
    if topic_arg or linked:
        return resolve_ctx(paths, topic_arg=topic_arg, cwd=here)
    if dubious:
        die("git refused repository due to dubious ownership: %s\n%s" % (here, dubious))
    root = dir_root(here)
    entry = _ctx_links.get_binding(root, mode="dir")
    if entry and entry.get("target"):
        return resolve_dir_on(paths, target=entry["target"], cwd=here)
    p = run_git(["rev-parse", "--path-format=absolute", "--git-dir"], cwd=root)
    if p.returncode == 0:
        ws = workspace_name(root, paths.ws_root)
        if not ws:
            die("cannot determine git workspace for: %s" % root)
        ws_dir = os.path.join(paths.ws_root, ws)
        if os.path.isfile(os.path.join(ws_dir, "workspace.json")):
            res = Resolved(paths)
            res.mode = "dir"
            res.root = root
            res.is_git = True
            res.ws = ws
            res.ws_dir = ws_dir
            res.checkout = root
            return res
        die(
            "no workspace found for repository: %s\n"
            "  Create one from a linked worktree or enable dir mode with /z-ctx-on." % root
        )
    die("not a linked worktree: %s\n  agent-context is only used in git worktrees and user-enabled directories." % here)


if __name__ == "__main__":
    _ctx_compat.ensure_utf8_stdio()
    if len(sys.argv) >= 4 and sys.argv[1] == "commit-scoped":
        p = load_paths()
        git_commit_scoped(p, sys.argv[2], sys.argv[3], sys.argv[4:])
    else:
        sys.exit("usage: _ctx_core.py commit-scoped <scope> <message> [extra-paths...]")
