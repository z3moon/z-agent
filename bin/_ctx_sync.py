"""Periodic multi-repo git synchronization, scheduling, conflict resolution, and alerts.

Shared by bin/z-sync, bin/ctx-remind, bin/ctx-start, and bin/ctx-hook.
Config lives in ~/.config/z-agent/sync.json (overridable via Z_SYNC_CONFIG).
State lives in ~/.local/state/z-agent/sync/ (overridable via Z_SYNC_STATE_DIR).
"""
import concurrent.futures
import copy
import datetime
import hashlib
import importlib.util
import json
import os
import random
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402
import _ctx_core  # noqa: E402
import _ctx_handoff  # noqa: E402

MODES = ("notify", "fetch", "ff", "rebase")
DEFAULT_DEFAULTS = {
    "interval": "15m",
    "mode": "ff",
    "push": False,
    "adaptive_backoff": False,
    "backoff_threshold": 3,
    "max_interval": "1h",
}
DEFAULT_CONFIG = {
    "defaults": dict(DEFAULT_DEFAULTS),
    "tick": "1m",
    "max_per_tick": 10,
    "max_parallel": 4,
    "max_parallel_per_host": 2,
    "error_max_backoff": "1h",
    "command_timeout": 60,
    "backup_retention_days": 30,
    "ai_resolver": None,
    "notify_desktop": False,
    "notify_cmd": None,
    "repos": [],
}

_DUR_RE = re.compile(r"^(\d+(?:\.\d+)?)\s*([smhd]?)$", re.I)
_DUR_UNIT = {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}
_IN_PROGRESS_PATHS = ("rebase-merge", "rebase-apply", "BISECT_LOG")
_IN_PROGRESS_REFS = ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD")
_AUTH_RE = re.compile(
    r"permission denied|authentication failed|could not read username|could not read password|"
    r"terminal prompts disabled|host key verification failed|invalid credentials|"
    r"the requested url returned error: 40[13]|http basic: access denied",
    re.I,
)
_MARKER_RE = re.compile(rb"^(?:<<<<<<< |=======\r?$|>>>>>>> )", re.M)
_SCP_RE = re.compile(r"^(?:[^@]+@)?([^:/]+):")
_LOG_MAX = 256 * 1024
_LOG_CMD_MAX_BYTES = 2048
_LOG_CMD_MAX_LINES = 30
_CRED_RE = re.compile(r"([a-zA-Z][a-zA-Z0-9+.-]*://[^/\s:@]+):[^/\s@]+@")
_SEEN_TTL = 7 * 86400
_BACKUP_PREFIX = "refs/z-agent/sync-backup/"
_LOG_LOCK = threading.Lock()
_TRACE_TLS = threading.local()


def now_ts():
    override = os.environ.get("Z_SYNC_NOW")
    if override:
        try:
            return float(override)
        except ValueError:
            pass
    return time.time()


def lock_timeout():
    try:
        val = float(os.environ.get("Z_SYNC_LOCK_TIMEOUT", "5.0"))
        return val if val >= 0 else 5.0
    except ValueError:
        return 5.0


def config_path():
    override = os.environ.get("Z_SYNC_CONFIG")
    if override:
        return _ctx_compat.expand_user(override)
    return os.path.join(_ctx_compat.home_dir(), ".config", "z-agent", "sync.json")


def state_dir():
    override = os.environ.get("Z_SYNC_STATE_DIR")
    if override:
        return _ctx_compat.expand_user(override)
    return os.path.join(_ctx_compat.home_dir(), ".local", "state", "z-agent", "sync")


def state_path():
    return os.path.join(state_dir(), "state.json")


def ext_dir():
    override = os.environ.get("Z_SYNC_EXT_DIR")
    if override:
        return _ctx_compat.expand_user(override)
    return os.path.join(_ctx_compat.home_dir(), ".config", "z-agent", "sync.d")


def parse_duration(val, field="duration"):
    """Parse a duration like '15m', '1h', or integer seconds into positive integer seconds."""
    if isinstance(val, bool):
        raise ValueError("%s must be a duration" % field)
    if isinstance(val, (int, float)):
        sec = int(val)
    elif isinstance(val, str):
        m = _DUR_RE.match(val.strip())
        if not m:
            raise ValueError("%s must look like 30s, 15m, 1h, or 1d (got %r)" % (field, val))
        sec = int(float(m.group(1)) * _DUR_UNIT[m.group(2).lower()])
    else:
        raise ValueError("%s must be a duration (got %r)" % (field, val))
    if sec <= 0:
        raise ValueError("%s must be greater than 0" % field)
    return sec


def format_duration(seconds):
    sec = max(0, int(round(seconds)))
    if sec >= 86400 and sec % 86400 == 0:
        return "%dd" % (sec // 86400)
    if sec >= 3600 and sec % 3600 == 0:
        return "%dh" % (sec // 3600)
    if sec >= 60 and sec % 60 == 0:
        return "%dm" % (sec // 60)
    return "%ds" % sec


def fmt_iso(ts):
    if not ts:
        return "-"
    return datetime.datetime.fromtimestamp(ts, tz=datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def repo_key(path, remote, branch):
    return "%s::%s::%s" % (_ctx_compat.path_key(path), remote, branch)


def validate_resolver(val, field="ai_resolver"):
    if val is None:
        return None
    if isinstance(val, list):
        val = {"cmd": val}
    if not isinstance(val, dict):
        raise ValueError("%s must be null, a command list, or an object with 'cmd'" % field)
    cmd = val.get("cmd")
    if not isinstance(cmd, list) or not cmd or not all(isinstance(x, str) and x for x in cmd):
        raise ValueError("%s.cmd must be a non-empty list of strings" % field)
    timeout = val.get("timeout", 300)
    if isinstance(timeout, bool) or not isinstance(timeout, (int, float)) or timeout <= 0:
        raise ValueError("%s.timeout must be a positive number" % field)
    return {"cmd": list(cmd), "timeout": int(timeout)}


def normalize_config(raw):
    cfg = copy.deepcopy(DEFAULT_CONFIG)
    if not isinstance(raw, dict):
        raise ValueError("sync.json must be a JSON object")
    raw_def = raw.get("defaults")
    if raw_def is not None:
        if not isinstance(raw_def, dict):
            raise ValueError("defaults must be an object")
        for k, v in raw_def.items():
            if k in DEFAULT_DEFAULTS:
                cfg["defaults"][k] = v
    if cfg["defaults"]["mode"] not in MODES:
        raise ValueError("defaults.mode must be one of %s" % ", ".join(MODES))
    parse_duration(cfg["defaults"]["interval"], "defaults.interval")
    parse_duration(cfg["defaults"]["max_interval"], "defaults.max_interval")
    cfg["defaults"]["push"] = bool(cfg["defaults"]["push"])
    cfg["defaults"]["adaptive_backoff"] = bool(cfg["defaults"]["adaptive_backoff"])
    thr = cfg["defaults"]["backoff_threshold"]
    if isinstance(thr, bool) or not isinstance(thr, int) or thr < 1:
        raise ValueError("defaults.backoff_threshold must be an integer >= 1")

    for k in ("tick", "error_max_backoff"):
        if k in raw:
            parse_duration(raw[k], k)
            cfg[k] = raw[k]
    for k in ("max_per_tick", "max_parallel", "max_parallel_per_host", "command_timeout", "backup_retention_days"):
        if k in raw:
            v = raw[k]
            if isinstance(v, bool) or not isinstance(v, int) or v < 1:
                raise ValueError("%s must be an integer >= 1" % k)
            cfg[k] = v
    if "ai_resolver" in raw:
        cfg["ai_resolver"] = validate_resolver(raw["ai_resolver"], "ai_resolver")
    if "notify_desktop" in raw:
        cfg["notify_desktop"] = bool(raw["notify_desktop"])
    if "notify_cmd" in raw:
        nc = raw["notify_cmd"]
        if nc is None:
            cfg["notify_cmd"] = None
        elif isinstance(nc, list) and nc and all(isinstance(x, str) and x for x in nc):
            cfg["notify_cmd"] = list(nc)
        else:
            raise ValueError("notify_cmd must be null or a non-empty list of strings")

    repos = raw.get("repos", [])
    if not isinstance(repos, list):
        raise ValueError("repos must be a list")
    cleaned = []
    seen_keys = set()
    for i, item in enumerate(repos):
        if not isinstance(item, dict):
            raise ValueError("repos[%d] must be an object" % i)
        p = item.get("path")
        if not isinstance(p, str) or not p.strip():
            raise ValueError("repos[%d].path must be a non-empty string" % i)
        remote = item.get("remote") or "origin"
        branch = item.get("branch") or "main"
        if not isinstance(remote, str) or not isinstance(branch, str):
            raise ValueError("repos[%d].remote and branch must be strings" % i)
        if remote.startswith("-") or branch.startswith("-"):
            raise ValueError("repos[%d].remote and branch cannot start with '-'" % i)
        entry = {"path": _ctx_compat.short_path(_ctx_compat.expand_user(p.strip())), "remote": remote, "branch": branch}
        if "mode" in item and item["mode"] is not None:
            if item["mode"] not in MODES:
                raise ValueError("repos[%d].mode must be one of %s" % (i, ", ".join(MODES)))
            entry["mode"] = item["mode"]
        if "push" in item and item["push"] is not None:
            entry["push"] = bool(item["push"])
        if "interval" in item and item["interval"] is not None:
            parse_duration(item["interval"], "repos[%d].interval" % i)
            entry["interval"] = item["interval"]
        if "adaptive_backoff" in item and item["adaptive_backoff"] is not None:
            entry["adaptive_backoff"] = bool(item["adaptive_backoff"])
        if "backoff_threshold" in item and item["backoff_threshold"] is not None:
            bt = item["backoff_threshold"]
            if isinstance(bt, bool) or not isinstance(bt, int) or bt < 1:
                raise ValueError("repos[%d].backoff_threshold must be an integer >= 1" % i)
            entry["backoff_threshold"] = bt
        if "max_interval" in item and item["max_interval"] is not None:
            parse_duration(item["max_interval"], "repos[%d].max_interval" % i)
            entry["max_interval"] = item["max_interval"]
        if "ai_resolver" in item and item["ai_resolver"] is not None:
            entry["ai_resolver"] = validate_resolver(item["ai_resolver"], "repos[%d].ai_resolver" % i)
        k = repo_key(entry["path"], remote, branch)
        if k in seen_keys:
            continue
        seen_keys.add(k)
        cleaned.append(entry)
    cfg["repos"] = cleaned
    return cfg


def load_config():
    p = config_path()
    if not os.path.isfile(p):
        return copy.deepcopy(DEFAULT_CONFIG)
    with open(p, encoding="utf-8") as fh:
        raw = json.load(fh)
    return normalize_config(raw)


def save_config(cfg):
    norm = normalize_config(cfg)
    p = config_path()
    os.makedirs(os.path.dirname(p) or ".", exist_ok=True)
    tmp = "%s.%d.tmp" % (p, os.getpid())
    _ctx_compat.write_text_lf(tmp, json.dumps(norm, indent=2, ensure_ascii=False) + "\n")
    _ctx_compat.atomic_replace(tmp, p)
    return norm


def effective(cfg, entry):
    d = cfg["defaults"]
    return {
        "mode": entry.get("mode", d["mode"]),
        "push": entry.get("push", d["push"]),
        "interval_sec": parse_duration(entry.get("interval", d["interval"]), "interval"),
        "adaptive_backoff": entry.get("adaptive_backoff", d["adaptive_backoff"]),
        "backoff_threshold": entry.get("backoff_threshold", d["backoff_threshold"]),
        "max_interval_sec": parse_duration(entry.get("max_interval", d["max_interval"]), "max_interval"),
        "ai_resolver": entry.get("ai_resolver", cfg.get("ai_resolver")),
    }


def _read_json_file(path, default):
    if not os.path.isfile(path):
        return copy.deepcopy(default)
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else copy.deepcopy(default)
    except (OSError, ValueError):
        return copy.deepcopy(default)


def _write_json_atomic(path, data):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = "%s.%d.%d.tmp" % (path, os.getpid(), threading.get_ident())
    _ctx_compat.write_text_lf(tmp, json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    _ctx_compat.atomic_replace(tmp, path)


def load_state():
    data = _read_json_file(state_path(), {"repos": {}})
    if not isinstance(data.get("repos"), dict):
        data["repos"] = {}
    return data


def update_state(fn):
    sd = state_dir()
    os.makedirs(sd, exist_ok=True)
    lp = os.path.join(sd, "state.lock")
    with _ctx_compat.file_lock(lp, timeout=15.0, poll=0.05):
        data = load_state()
        result = fn(data)
        _write_json_atomic(state_path(), data)
        has_alerts = any(
            isinstance(st, dict) and (st.get("alert_key") or compute_alert_key(st.get("mode", "ff"), st))
            for st in (data.get("repos") or {}).values()
        )
        sentinel = os.path.join(sd, "has-alerts")
        try:
            if has_alerts:
                _ctx_compat.write_text_lf(sentinel, "1\n")
            elif os.path.exists(sentinel):
                os.unlink(sentinel)
        except OSError:
            pass
        return result


def _fmt_log_ts(ts=None):
    return time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(now_ts() if ts is None else ts))


def _redact(text):
    return _CRED_RE.sub(r"\1:***@", text)


def _format_cmd_output(out, err):
    out_s = (out or "").rstrip("\r\n")
    err_s = (err or "").rstrip("\r\n")
    if out_s and err_s:
        combined = out_s + "\n" + err_s
    else:
        combined = out_s or err_s
    if not combined:
        return []
    combined = _redact(combined)
    lines = [ln.rsplit("\r", 1)[-1] for ln in combined.replace("\r\n", "\n").split("\n")]
    truncated = False
    if len(lines) > _LOG_CMD_MAX_LINES:
        lines = lines[-_LOG_CMD_MAX_LINES:]
        truncated = True
    kept = []
    used = 0
    for ln in reversed(lines):
        raw = ln.encode("utf-8", "replace")
        cost = len(raw) + 1
        if kept and used + cost > _LOG_CMD_MAX_BYTES:
            truncated = True
            break
        if not kept and len(raw) > _LOG_CMD_MAX_BYTES:
            ln = raw[-_LOG_CMD_MAX_BYTES:].decode("utf-8", "ignore")
            truncated = True
        kept.append(ln)
        used += cost
    kept.reverse()
    if truncated:
        kept.insert(0, "... (truncated)")
    return kept


def _record_trace(argv, rc, ms, out, err):
    buf = getattr(_TRACE_TLS, "buf", None)
    if buf is not None:
        buf.append((list(argv), rc, ms, out, err))


def _is_traced_git(args):
    i = 0
    n = len(args)
    while i < n:
        tok = args[i]
        if tok in ("-C", "-c", "--git-dir", "--work-tree", "--namespace"):
            i += 2
            continue
        if tok.startswith("-"):
            i += 1
            continue
        if tok == "worktree":
            return i + 1 < n and args[i + 1] in ("add", "remove", "prune")
        return tok in ("ls-remote", "fetch", "push", "merge", "cherry-pick", "reset", "update-ref", "add")
    return False


def _fmt_sha_summary(prev_st, new_st):
    prev_l = ((prev_st or {}).get("local_sha") or "")[:7]
    prev_r = ((prev_st or {}).get("remote_sha") or "")[:7]
    new_l = (new_st.get("local_sha") or "")[:7]
    new_r = (new_st.get("remote_sha") or "")[:7]
    if prev_l and new_l and prev_l != new_l:
        return "%s..%s" % (prev_l, new_l)
    if prev_r and new_r and prev_r != new_r and new_l == new_r:
        return "%s..%s" % (prev_r, new_r)
    if new_l and new_r and new_l != new_r:
        return "local=%s remote=%s" % (new_l, new_r)
    return new_l or new_r


def log_entry(header, traces=None):
    sd = state_dir()
    lp = os.path.join(sd, "sync.log")
    parts = ["%s %s\n" % (_fmt_log_ts(), _redact(header))]
    for argv, rc, ms, out, err in (traces or ()):
        cmd_s = " ".join(shlex.quote(_redact(str(a))) for a in argv)
        parts.append("  $ %s [rc=%d %dms]\n" % (cmd_s, rc, ms))
        for ln in _format_cmd_output(out, err):
            parts.append("    %s\n" % ln)
    block = "".join(parts)
    with _LOG_LOCK:
        try:
            os.makedirs(sd, exist_ok=True)
            with open(lp, "a", encoding="utf-8", newline="\n") as fh:
                fh.write(block)
            if os.path.getsize(lp) > _LOG_MAX:
                with open(lp, "rb") as fh:
                    fh.seek(-(_LOG_MAX // 2), os.SEEK_END)
                    tail = fh.read()
                nl = tail.find(b"\n")
                tail = tail[nl + 1:] if nl >= 0 else b""
                # Advance to the next header line so trimming never leaves an orphan indented line.
                while tail.startswith((b" ", b"\t")):
                    nl = tail.find(b"\n")
                    tail = tail[nl + 1:] if nl >= 0 else b""
                with open(lp, "wb") as fh:
                    fh.write(tail)
        except OSError:
            pass


def log_line(msg):
    log_entry(msg)


def noninteractive_env(extra=None):
    env = dict(os.environ)
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GCM_INTERACTIVE"] = "never"
    if not env.get("GIT_SSH_COMMAND"):
        env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes -o ConnectTimeout=10"
    if extra:
        env.update(extra)
    return env


def run_cmd(argv, cwd=None, timeout=60, env=None, display_argv=None, always_trace=False, expected_rc=(0,)):
    t0 = time.monotonic()
    shown = display_argv if display_argv is not None else argv
    try:
        p = subprocess.Popen(
            argv,
            cwd=cwd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=env,
            **_ctx_compat.popen_group_kwargs(),
        )
    except OSError as e:
        ms = int(round((time.monotonic() - t0) * 1000))
        if always_trace or 127 not in expected_rc:
            _record_trace(shown, 127, ms, "", str(e))
        return 127, "", str(e)
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        _ctx_compat.terminate_tree(p)
        try:
            out, err = p.communicate(timeout=2)
        except subprocess.TimeoutExpired:
            out, err = b"", b""
        ms = int(round((time.monotonic() - t0) * 1000))
        out_s = out.decode("utf-8", "replace")
        err_s = "timed out after %ds" % timeout
        if always_trace or 124 not in expected_rc:
            _record_trace(shown, 124, ms, out_s, err_s)
        return 124, out_s, err_s
    ms = int(round((time.monotonic() - t0) * 1000))
    out_s = out.decode("utf-8", "replace")
    err_s = err.decode("utf-8", "replace")
    if always_trace or p.returncode not in expected_rc:
        _record_trace(shown, p.returncode, ms, out_s, err_s)
    return p.returncode, out_s, err_s


def run_git(repo, args, timeout=60, env=None, expected_rc=(0,)):
    arg_list = list(args)
    return run_cmd(
        ["git", "-C", repo] + arg_list,
        timeout=timeout,
        env=noninteractive_env(env),
        always_trace=_is_traced_git(arg_list),
        expected_rc=expected_rc,
    )


def _run_git_marked_traced(git_dir, root, args, timeout):
    argv = ["git", "-C", root] + list(args)
    t0 = time.monotonic()
    try:
        res = _ctx_core.run_git_marked(
            git_dir,
            root,
            args,
            check=False,
            env=noninteractive_env(),
            capture=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        ms = int(round((time.monotonic() - t0) * 1000))
        _record_trace(argv, 124, ms, "", "timed out after %ds" % timeout)
        raise
    except OSError as e:
        ms = int(round((time.monotonic() - t0) * 1000))
        _record_trace(argv, 127, ms, "", str(e))
        raise
    ms = int(round((time.monotonic() - t0) * 1000))
    out_s = res.stdout.decode("utf-8", "replace") if isinstance(res.stdout, bytes) else (res.stdout or "")
    err_s = res.stderr.decode("utf-8", "replace") if isinstance(res.stderr, bytes) else (res.stderr or "")
    _record_trace(argv, res.returncode, ms, out_s, err_s)
    return res


def is_auth_error(stderr):
    return bool(_AUTH_RE.search(stderr or ""))


def remote_host(url):
    if not url:
        return "local"
    if "://" in url:
        parsed = urllib.parse.urlparse(url)
        if parsed.scheme == "file" or not parsed.hostname:
            return "local"
        return parsed.hostname.lower()
    m = _SCP_RE.match(url)
    if m and not os.path.isabs(url):
        return m.group(1).lower()
    return "local"


def git_dirs(repo):
    """Return (git_dir, git_common_dir) for repo, or (None, None) if not a git repo."""
    rc, out, _ = run_git(repo, ["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"], timeout=10)
    if rc != 0:
        return None, None
    lines = [l.strip() for l in out.splitlines() if l.strip()]
    if len(lines) < 2:
        return None, None
    return _ctx_compat.canon_path(lines[0]), _ctx_compat.canon_path(lines[1])


def branch_worktree(repo, branch):
    """Return canonical worktree path where refs/heads/<branch> is checked out, or None."""
    target = "refs/heads/" + branch
    rc, out, _ = run_git(repo, ["worktree", "list", "--porcelain"], timeout=15)
    if rc != 0:
        return None
    cur_wt = None
    for line in out.splitlines() + [""]:
        if line.startswith("worktree "):
            cur_wt = line[len("worktree "):].strip()
        elif line.startswith("branch ") and cur_wt:
            if line[len("branch "):].strip() == target:
                return _ctx_compat.canon_path(cur_wt)
        elif not line.strip():
            cur_wt = None
    return None


def in_progress_op(repo, gdir):
    for name in _IN_PROGRESS_PATHS:
        if os.path.exists(os.path.join(gdir, name)):
            return name
    for ref in _IN_PROGRESS_REFS:
        if run_git(repo, ["rev-parse", "-q", "--verify", ref], timeout=10, expected_rc=(0, 1, 128))[0] == 0:
            return ref
    return None


def compute_alert_key(mode, st):
    status = st.get("status", "")
    local_sha = (st.get("local_sha") or "")[:12]
    remote_sha = (st.get("remote_sha") or "")[:12]
    reason = st.get("reason") or ""
    if status in ("conflict", "blocked-dirty", "auth-error"):
        return "%s:%s:%s:%s" % (status, local_sha, remote_sha, reason)
    if status == "error" and int(st.get("consecutive_errors") or 0) >= 2:
        return "error:%s" % reason[:80]
    if status == "behind" and mode == "notify":
        return "behind:%s:%s" % (local_sha, remote_sha)
    if status == "diverged" and mode in ("notify", "fetch", "ff"):
        return "diverged:%s:%s" % (local_sha, remote_sha)
    return ""


def initial_due(now, key, interval_sec):
    digest = hashlib.sha256(("%s\0%s" % (_ctx_compat.host_name(), key)).encode("utf-8")).digest()
    slot = int.from_bytes(digest[:8], "big") % max(1, interval_sec)
    return now + slot


def schedule_next(cfg, eff, st, now, changed, status):
    interval = eff["interval_sec"]
    max_interval = max(interval, eff["max_interval_sec"])
    err_max = max(interval, parse_duration(cfg["error_max_backoff"], "error_max_backoff"))
    no_jitter = os.environ.get("Z_SYNC_NO_JITTER") == "1"

    if status in ("error", "auth-error"):
        errs = int(st.get("consecutive_errors") or 0) + 1
        st["consecutive_errors"] = errs
        st["consecutive_unchanged"] = 0
        base = interval * (2 ** min(errs - 1, 10))
        if status == "auth-error":
            base = max(base, max(interval * 2, 1800))
        cur = min(base, err_max)
    else:
        prev_errs = int(st.get("consecutive_errors") or 0)
        st["consecutive_errors"] = 0
        if changed or prev_errs > 0:
            st["consecutive_unchanged"] = 0
            cur = interval
        elif eff["adaptive_backoff"]:
            prev = int(st.get("current_interval") or interval)
            if prev < interval:
                prev = interval
            unchanged = int(st.get("consecutive_unchanged") or 0) + 1
            if unchanged >= eff["backoff_threshold"] and prev < max_interval:
                cur = min(prev * 2, max_interval)
                st["consecutive_unchanged"] = 0
            else:
                cur = min(prev, max_interval)
                st["consecutive_unchanged"] = unchanged
        else:
            st["consecutive_unchanged"] = 0
            cur = interval

    st["current_interval"] = cur
    delay = cur if no_jitter else cur * random.uniform(0.9, 1.1)
    st["last_check"] = now
    st["next_due"] = now + delay


def _load_ext_attr(attr_name):
    d = ext_dir()
    if not os.path.isdir(d):
        return []
    fns = []
    for name in sorted(os.listdir(d)):
        if not name.endswith(".py") or name.startswith("_"):
            continue
        p = os.path.join(d, name)
        if not os.path.isfile(p):
            continue
        try:
            spec = importlib.util.spec_from_file_location("z_sync_ext_" + name[:-3], p)
            if spec and spec.loader:
                mod = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(mod)
                for fn in getattr(mod, attr_name, ()):
                    if callable(fn):
                        fns.append(fn)
        except Exception as e:
            log_line("ext error %s: %s" % (name, e))
    return fns


def _load_ext_resolvers():
    return _load_ext_attr("AI_RESOLVERS")


def _current_tool_id():
    if os.environ.get("CLAUDE_CODE_SESSION_ID"):
        return "claude"
    if os.environ.get("CODEX_THREAD_ID"):
        return "codex"
    if os.environ.get("ANTIGRAVITY_CONVERSATION_ID"):
        return "agy"
    return ""


def pick_ai_resolver(eff, repo, branch, conflict_files):
    if eff["ai_resolver"]:
        return eff["ai_resolver"]
    for fn in _load_ext_resolvers():
        try:
            res = fn(repo, branch, list(conflict_files))
            if res:
                return validate_resolver(res, "sync.d resolver")
        except Exception as e:
            log_line("ext resolver error for %s: %s" % (repo, e))
    return None


def _is_codex_cli(path):
    """Return True when path looks like Codex CLI rather than an unrelated binary named codex."""
    rc, out, err = run_cmd([path, "exec", "--help"], timeout=3)
    if rc != 0:
        return False
    combined = (out or "") + "\n" + (err or "")
    return "--dangerously-bypass-approvals-and-sandbox" in combined or "--full-auto" in combined


def detect_ai_clis():
    """Return installed headless AI CLI candidates on this machine without mutating config.

    Intended for interactive setup only; z-sync run never auto-detects or invokes unconfigured CLIs.
    """
    found = []
    seen_cmds = set()
    cur_tool = _current_tool_id()

    def _add(cid, name, bin_path, cmd, source="builtin", timeout=300, current=False, tool=""):
        key = tuple(cmd)
        if key in seen_cmds:
            return
        seen_cmds.add(key)
        is_cur = bool(current) or (bool(cur_tool) and (cid == cur_tool or tool == cur_tool))
        found.append({
            "id": cid,
            "name": name,
            "path": bin_path,
            "cmd": list(cmd),
            "timeout": int(timeout),
            "source": source,
            "current": is_cur,
        })

    for fn in _load_ext_attr("AI_CANDIDATES"):
        try:
            res = fn()
            if isinstance(res, dict) and res.get("cmd"):
                val = validate_resolver(res, "sync.d candidate")
                label = os.path.basename(val["cmd"][0])
                _add(
                    str(res.get("id") or ("ext-" + label)),
                    str(res.get("name") or ("Extension (%s)" % label)),
                    val["cmd"][0],
                    val["cmd"],
                    source="sync.d",
                    timeout=val["timeout"],
                    current=bool(res.get("current", False)),
                    tool=str(res.get("tool") or ""),
                )
        except Exception as e:
            log_line("ext candidate error: %s" % e)

    for fn in _load_ext_resolvers():
        try:
            res = fn("", "", [])
            if res:
                val = validate_resolver(res, "sync.d resolver")
                label = os.path.basename(val["cmd"][0])
                _add("ext-" + label, "Extension (%s)" % label, val["cmd"][0], val["cmd"], source="sync.d", timeout=val["timeout"])
        except Exception as e:
            log_line("ext detect error: %s" % e)

    agy = shutil.which("agy")
    if agy:
        _add("agy", "Antigravity (agy)", agy, [agy, "--dangerously-skip-permissions", "-p", "{prompt}"])

    claude = shutil.which("claude")
    if claude:
        _add("claude", "Claude Code (claude)", claude, [claude, "-p", "--dangerously-skip-permissions", "{prompt}"])

    codex = shutil.which("codex")
    if codex and _is_codex_cli(codex):
        _add("codex", "Codex CLI (codex)", codex, [codex, "exec", "--dangerously-bypass-approvals-and-sandbox", "{prompt}"])

    found.sort(key=lambda item: (0 if item["current"] else 1, 0 if item["source"] == "sync.d" else 1))
    return found


def _create_backup_ref(repo, branch, sha, retention_days, timeout):
    ts = datetime.datetime.fromtimestamp(now_ts(), tz=datetime.timezone.utc).strftime("%Y%m%d-%H%M%S")
    base_ref = "%s%s/%s" % (_BACKUP_PREFIX, branch, ts)
    ref = base_ref
    if run_git(repo, ["rev-parse", "-q", "--verify", ref], timeout=10, expected_rc=(0, 1, 128))[0] == 0:
        ref = "%s-%04x" % (base_ref, random.getrandbits(16))
    rc, _, _ = run_git(repo, ["update-ref", ref, sha], timeout=timeout)
    if rc != 0:
        return ""
    cutoff = now_ts() - retention_days * 86400
    rc2, out, _ = run_git(
        repo,
        ["for-each-ref", "--format=%(refname) %(committerdate:unix)", _BACKUP_PREFIX + branch + "/"],
        timeout=timeout,
    )
    if rc2 == 0:
        for line in out.splitlines():
            parts = line.rsplit(" ", 1)
            if len(parts) != 2 or parts[0] == ref:
                continue
            rname = parts[0]
            try:
                suffix = rname.rsplit("/", 1)[-1]
                dt = datetime.datetime.strptime(suffix, "%Y%m%d-%H%M%S").replace(tzinfo=datetime.timezone.utc)
                age_ts = dt.timestamp()
            except ValueError:
                try:
                    age_ts = float(parts[1])
                except ValueError:
                    continue
            if age_ts < cutoff:
                run_git(repo, ["update-ref", "-d", rname], timeout=timeout)
    return ref


def _unmerged_files(wt_dir):
    rc, out, _ = run_git(wt_dir, ["diff", "--name-only", "-z", "--diff-filter=U"], timeout=15)
    if rc != 0:
        return None
    return [t for t in out.split("\0") if t]


def _snapshot_non_conflict(wt_dir, allowed):
    """Snapshot status, index entries, and worktree digests for paths outside allowed."""
    rc_st, out_st, _ = run_git(wt_dir, ["status", "--porcelain", "-z", "-uall"], timeout=15)
    rc_ls, out_ls, _ = run_git(wt_dir, ["ls-files", "-s", "-z"], timeout=15)
    if rc_st != 0 or rc_ls != 0:
        return None
    st_entries = []
    tokens = [t for t in out_st.split("\0") if t]
    idx = 0
    while idx < len(tokens):
        tok = tokens[idx]
        code = tok[:2]
        path_part = tok[3:] if len(tok) > 3 else ""
        if ("R" in code or "C" in code) and idx + 1 < len(tokens):
            orig = tokens[idx + 1]
            if path_part not in allowed or orig not in allowed:
                st_entries.append((tok, orig))
            idx += 2
            continue
        if path_part not in allowed:
            st_entries.append((tok,))
        idx += 1
    ls_entries = []
    for tok in out_ls.split("\0"):
        if not tok:
            continue
        meta, _, path_part = tok.partition("\t")
        if path_part not in allowed:
            ls_entries.append(tok)
    return tuple(sorted(st_entries)), tuple(sorted(ls_entries))


def _run_ai_resolve(resolver, wt_dir, repo, branch, commit_sha, prev_head, conflict_files):
    prompt = (
        "Resolve the git cherry-pick conflicts in the current working directory.\n"
        "Repository: %s\nBranch: %s\nCommit being applied: %s\n"
        "Conflicted files:\n%s\n\n"
        "Rules:\n"
        "- Edit ONLY the conflicted files listed above.\n"
        "- Preserve the intent of both sides where possible.\n"
        "- Remove all git conflict markers (<<<<<<<, =======, >>>>>>>).\n"
        "- Do NOT create extra files, do NOT run git push, and do NOT run git commit or git cherry-pick --continue.\n"
        % (repo, branch, commit_sha, "\n".join("- " + f for f in conflict_files))
    )
    prompt_file = None
    try:
        argv = []
        display_argv = []
        prompt_tag = "<prompt:%d bytes>" % len(prompt.encode("utf-8"))
        used_prompt = False
        for tok in resolver["cmd"]:
            if tok == "{prompt}":
                argv.append(prompt)
                display_argv.append(prompt_tag)
                used_prompt = True
            elif tok == "{prompt_file}":
                if not prompt_file:
                    fd, prompt_file = tempfile.mkstemp(prefix="z-sync-prompt-", suffix=".txt")
                    os.close(fd)
                    _ctx_compat.write_text_lf(prompt_file, prompt)
                argv.append(prompt_file)
                display_argv.append(prompt_file)
                used_prompt = True
            else:
                argv.append(tok)
                display_argv.append(tok)
        if not used_prompt:
            argv.append(prompt)
            display_argv.append(prompt_tag)

        extra_env = {
            "Z_SYNC_REPO": repo,
            "Z_SYNC_BRANCH": branch,
            "Z_SYNC_COMMIT": commit_sha,
            "Z_SYNC_CONFLICT_FILES": "\n".join(conflict_files),
            "Z_SYNC_WORKTREE": wt_dir,
        }
        allowed = set(conflict_files)
        pre_snap = _snapshot_non_conflict(wt_dir, allowed)
        if pre_snap is None:
            return False, "ai-pre-snapshot-failed"
        rc, _, err = run_cmd(
            argv,
            cwd=wt_dir,
            timeout=resolver["timeout"],
            env=noninteractive_env(extra_env),
            display_argv=display_argv,
            always_trace=True,
        )
        if rc != 0:
            return False, "ai-exit-%d: %s" % (rc, (err or "").strip().splitlines()[-1] if (err or "").strip() else "")

        # Reject if the AI aborted or committed directly because the prompt forbids committing.
        in_cp = run_git(wt_dir, ["rev-parse", "-q", "--verify", "CHERRY_PICK_HEAD"], timeout=10, expected_rc=(0, 1, 128))[0] == 0
        if not in_cp:
            return False, "ai-did-not-finish-cherry-pick"

        post_snap = _snapshot_non_conflict(wt_dir, allowed)
        if post_snap is None:
            return False, "ai-post-snapshot-failed"
        if post_snap != pre_snap:
            return False, "ai-touched-outside-conflict"

        for rel in conflict_files:
            full = os.path.join(wt_dir, rel)
            if os.path.isfile(full):
                try:
                    with open(full, "rb") as fh:
                        data = fh.read()
                except OSError:
                    return False, "ai-unreadable:%s" % rel
                if _MARKER_RE.search(data):
                    return False, "ai-markers-remain:%s" % rel

        unmerged = _unmerged_files(wt_dir)
        if unmerged is None:
            return False, "ai-diff-failed"
        if unmerged or conflict_files:
            rc_a, _, err_a = run_git(wt_dir, ["add", "-A", "--"] + list(conflict_files), timeout=15)
            if rc_a != 0:
                return False, "ai-add-failed:%s" % (err_a.strip().splitlines()[-1] if err_a.strip() else "")
        unmerged2 = _unmerged_files(wt_dir)
        if unmerged2 is None or unmerged2:
            return False, "ai-still-unmerged"

        rc_empty = run_git(wt_dir, ["diff", "--cached", "--quiet"], timeout=15, expected_rc=(0, 1))[0]
        if rc_empty == 0:
            rc_c, _, err_c = run_git(wt_dir, ["cherry-pick", "--skip"], timeout=30)
            if rc_c != 0:
                return False, "ai-skip-failed:%s" % (err_c.strip().splitlines()[-1] if err_c.strip() else "")
        elif rc_empty == 1:
            rc_c, _, err_c = run_git(wt_dir, ["-c", "core.editor=true", "cherry-pick", "--continue"], timeout=30)
            if rc_c != 0:
                return False, "ai-continue-failed:%s" % (err_c.strip().splitlines()[-1] if err_c.strip() else "")
        else:
            return False, "ai-diff-cached-failed"
        return True, ""
    finally:
        if prompt_file and os.path.exists(prompt_file):
            try:
                os.unlink(prompt_file)
            except OSError:
                pass


def _rebase_in_temp_worktree(repo, common_dir, branch, base_sha, local_sha, remote_sha, eff, timeout):
    """Replay base_sha..local_sha onto remote_sha in a temporary detached worktree.

    Returns (new_sha, conflict_files, ai_used, reason).
    """
    rc, out, err = run_git(repo, ["rev-list", "--reverse", "%s..%s" % (base_sha, local_sha)], timeout=timeout)
    if rc != 0:
        return "", [], False, "rev-list-failed: %s" % err.strip()
    commits = [c.strip() for c in out.splitlines() if c.strip()]
    if not commits:
        return remote_sha, [], False, ""

    rand = "%08x" % random.getrandbits(32)
    wt_dir = os.path.join(common_dir, "z-sync-wt-%d-%s" % (os.getpid(), rand))
    rc, _, err = run_git(repo, ["worktree", "add", "--detach", wt_dir, remote_sha], timeout=timeout)
    if rc != 0:
        return "", [], False, "worktree-add-failed: %s" % err.strip()
    ai_used = False
    try:
        for c in commits:
            rc_h, prev_out, _ = run_git(wt_dir, ["rev-parse", "HEAD"], timeout=10)
            prev_head = prev_out.strip() if rc_h == 0 else ""
            rc_cp, _, err_cp = run_git(wt_dir, ["cherry-pick", c], timeout=timeout)
            if rc_cp == 0:
                continue
            cfiles = _unmerged_files(wt_dir) or []
            if not cfiles:
                if run_git(wt_dir, ["diff", "--cached", "--quiet"], timeout=15, expected_rc=(0, 1))[0] == 0:
                    run_git(wt_dir, ["cherry-pick", "--skip"], timeout=15)
                    continue
                run_git(wt_dir, ["cherry-pick", "--abort"], timeout=15)
                return "", [], ai_used, "cherry-pick-failed: %s" % (err_cp.strip().splitlines()[-1] if err_cp.strip() else c)
            resolver = pick_ai_resolver(eff, repo, branch, cfiles)
            if not resolver:
                run_git(wt_dir, ["cherry-pick", "--abort"], timeout=15)
                return "", cfiles, ai_used, "conflict"
            ok, ai_reason = _run_ai_resolve(resolver, wt_dir, repo, branch, c, prev_head, cfiles)
            if not ok:
                run_git(wt_dir, ["cherry-pick", "--abort"], timeout=15)
                return "", cfiles, ai_used, ai_reason or "ai-failed"
            ai_used = True
        rc_end, end_out, _ = run_git(wt_dir, ["rev-parse", "HEAD"], timeout=10)
        if rc_end != 0:
            return "", [], ai_used, "rev-parse-head-failed"
        return end_out.strip(), [], ai_used, ""
    finally:
        run_git(repo, ["worktree", "remove", "--force", wt_dir], timeout=30)
        if os.path.exists(wt_dir):
            shutil.rmtree(wt_dir, ignore_errors=True)
        run_git(repo, ["worktree", "prune"], timeout=15)


def _acquire_repo_locks(common_dir, with_handoff=False):
    t = lock_timeout()
    handles = []
    try:
        # Acquire handoff lock before ctx.lock consistently so concurrent runs never invert lock order.
        if with_handoff:
            handles.append(_ctx_compat.acquire_lock(os.path.join(common_dir, "ctx-handoff.lock"), timeout=t, poll=0.05))
        handles.append(_ctx_compat.acquire_lock(os.path.join(common_dir, "ctx.lock"), timeout=t, poll=0.05))
        return handles
    except BaseException:
        for fh in reversed(handles):
            _ctx_compat.release_lock(fh)
        raise


def _release_repo_locks(handles):
    for fh in reversed(handles):
        _ctx_compat.release_lock(fh)


def _wait_barrier(env_name):
    bdir = os.environ.get(env_name)
    if not bdir:
        return
    os.makedirs(bdir, exist_ok=True)
    _ctx_compat.write_text_lf(os.path.join(bdir, "ready"), str(os.getpid()) + "\n")
    go = os.path.join(bdir, "go")
    end = time.time() + 15.0
    while not os.path.exists(go) and time.time() < end:
        time.sleep(0.02)


def _is_standalone_blocked(repo, common_dir, paths):
    if not paths or not paths.data or not _ctx_core.standalone_remote(paths):
        return False
    _, code_common = git_dirs(paths.code)
    if code_common and common_dir:
        return _ctx_compat.same_path(common_dir, code_common)
    return _ctx_compat.same_path(repo, paths.code)


def _sync_one(cfg, entry, prev_state, remote_sha, ls_err, paths):
    repo = _ctx_compat.canon_path(entry["path"])
    remote = entry["remote"]
    branch = entry["branch"]
    eff = effective(cfg, entry)
    mode = eff["mode"]
    timeout = cfg["command_timeout"]
    st = copy.deepcopy(prev_state) if prev_state else {}
    st.update({"path": entry["path"], "remote": remote, "branch": branch, "mode": mode, "push": eff["push"]})

    def finish(status, reason="", changed=False):
        st["status"] = status
        st["reason"] = reason
        st["alert_key"] = compute_alert_key(mode, st)
        return st, changed

    if not os.path.isdir(repo):
        return finish("skipped", "missing-dir")
    gdir, common_dir = git_dirs(repo)
    if not gdir or not common_dir:
        return finish("skipped", "not-a-git-repo")
    op = in_progress_op(repo, gdir)
    if op:
        return finish("skipped", "in-progress:" + op)
    rc_u, url_out, _ = run_git(repo, ["remote", "get-url", remote], timeout=10)
    if rc_u != 0 or not url_out.strip():
        return finish("skipped", "no-remote:" + remote)

    if ls_err is not None:
        return finish("auth-error" if is_auth_error(ls_err) else "error", ls_err.strip().splitlines()[-1] if ls_err.strip() else "ls-remote-failed")
    if not remote_sha:
        return finish("skipped", "no-remote-branch:" + branch)

    rc_l, out_l, _ = run_git(repo, ["rev-parse", "--verify", "refs/heads/" + branch], timeout=10)
    if rc_l != 0:
        st["remote_sha"] = remote_sha
        st["local_sha"] = ""
        return finish("skipped", "no-local-branch:" + branch)
    local_sha = out_l.strip()

    # Clear sticky conflict automatically if the user moved either tip.
    if st.get("sticky_conflict"):
        if st.get("conflict_local") == local_sha and st.get("conflict_remote") == remote_sha:
            st["remote_sha"] = remote_sha
            st["local_sha"] = local_sha
            return finish("conflict", st.get("reason") or "sticky-conflict", changed=False)
        st["sticky_conflict"] = False
        st["conflict_files"] = []
        st.pop("conflict_local", None)
        st.pop("conflict_remote", None)

    prev_remote = st.get("remote_sha")
    prev_local = st.get("local_sha")
    prev_status = st.get("status")
    st["remote_sha"] = remote_sha
    st["local_sha"] = local_sha

    if (
        prev_remote == remote_sha
        and prev_local == local_sha
        and prev_status in ("up-to-date", "behind", "ahead", "diverged")
        and not (prev_status == "ahead" and eff["push"])
        and not (prev_status == "behind" and mode in ("fetch", "ff", "rebase"))
        and not (prev_status == "diverged" and mode == "rebase")
    ):
        keep_reason = "" if prev_status == "up-to-date" else st.get("reason", "")
        return finish(prev_status, keep_reason, changed=False)

    # Fetch outside ctx.lock only when remote_sha is absent locally.
    rc_e, _, _ = run_git(repo, ["cat-file", "-e", remote_sha + "^{commit}"], timeout=10, expected_rc=(0, 1))
    fetched = False
    if rc_e != 0 and mode in ("fetch", "ff", "rebase"):
        rc_f, _, err_f = run_git(
            repo,
            ["-c", "gc.auto=0", "-c", "maintenance.auto=false", "fetch", "--no-tags", remote, branch],
            timeout=timeout,
        )
        if rc_f != 0:
            msg = err_f.strip().splitlines()[-1] if err_f.strip() else "fetch-failed"
            return finish("auth-error" if is_auth_error(err_f) else "error", msg)
        fetched = True

    if local_sha == remote_sha:
        return finish("up-to-date", "", changed=fetched or prev_remote != remote_sha or prev_local != local_sha)

    rc_e2, _, _ = run_git(repo, ["cat-file", "-e", remote_sha + "^{commit}"], timeout=10, expected_rc=(0, 1))
    if rc_e2 != 0:
        # In notify mode we do not fetch, so compare against remote_sha only.
        return finish("behind", "notify-only", changed=prev_remote != remote_sha)

    l_anc_r = run_git(repo, ["merge-base", "--is-ancestor", local_sha, remote_sha], timeout=10, expected_rc=(0, 1))[0] == 0
    r_anc_l = run_git(repo, ["merge-base", "--is-ancestor", remote_sha, local_sha], timeout=10, expected_rc=(0, 1))[0] == 0

    if l_anc_r:
        if mode in ("notify", "fetch"):
            return finish("behind", "fetched" if fetched else "", changed=fetched or prev_remote != remote_sha)
        wt = branch_worktree(repo, branch)
        try:
            handles = _acquire_repo_locks(common_dir, with_handoff=bool(wt))
        except TimeoutError:
            return finish("skipped", "lock-busy")
        try:
            if branch_worktree(repo, branch) != wt:
                return finish("skipped", "worktree-changed")
            target_root = wt or repo
            target_gdir = git_dirs(wt)[0] if wt else common_dir
            if _ctx_core.recover_ctx_index_lock(target_gdir or common_dir, target_root, lock_wait=1.0):
                return finish("skipped", "index-lock-busy")
            if _ctx_core.wait_foreign_index_lock(target_gdir or common_dir, target_root, lock_wait=1.0):
                return finish("skipped", "foreign-index-lock")
            if wt:
                rc_sym, sym_out, _ = run_git(wt, ["symbolic-ref", "-q", "HEAD"], timeout=10, expected_rc=(0, 1))
                rc_hd, hd_out, _ = run_git(wt, ["rev-parse", "--verify", "HEAD"], timeout=10)
                if rc_sym != 0 or sym_out.strip() != "refs/heads/" + branch or rc_hd != 0 or hd_out.strip() != local_sha:
                    return finish("skipped", "tip-changed")
                op_wt = in_progress_op(wt, target_gdir or gdir)
                if op_wt:
                    return finish("skipped", "in-progress:" + op_wt)
                try:
                    res = _run_git_marked_traced(
                        target_gdir or common_dir,
                        wt,
                        ["merge", "--ff-only", remote_sha],
                        timeout,
                    )
                except (subprocess.TimeoutExpired, OSError) as e:
                    return finish("error", str(e))
                if res.returncode != 0:
                    return finish("blocked-dirty", "ff-only-rejected", changed=fetched)
            else:
                try:
                    res = _run_git_marked_traced(
                        common_dir,
                        repo,
                        ["update-ref", "refs/heads/" + branch, remote_sha, local_sha],
                        timeout,
                    )
                except (subprocess.TimeoutExpired, OSError) as e:
                    return finish("error", str(e))
                if res.returncode != 0:
                    return finish("skipped", "tip-changed", changed=fetched)
            st["local_sha"] = remote_sha
            return finish("up-to-date", "fast-forwarded", changed=True)
        finally:
            _release_repo_locks(handles)

    if r_anc_l:
        if not eff["push"]:
            return finish("ahead", "", changed=prev_local != local_sha)
        if _is_standalone_blocked(repo, common_dir, paths):
            return finish("skipped", "standalone-remote")
        rc_p, _, err_p = run_git(repo, ["push", remote, "%s:%s" % (branch, branch)], timeout=timeout)
        if rc_p != 0:
            msg = err_p.strip().splitlines()[-1] if err_p.strip() else "push-failed"
            return finish("auth-error" if is_auth_error(err_p) else "error", msg)
        st["remote_sha"] = local_sha
        return finish("up-to-date", "pushed", changed=True)

    # Diverged.
    if mode != "rebase":
        return finish("diverged", "fetched" if fetched else "", changed=fetched or prev_remote != remote_sha)

    rc_mb, mb_out, _ = run_git(repo, ["merge-base", local_sha, remote_sha], timeout=15)
    if rc_mb != 0 or not mb_out.strip():
        return finish("error", "no-merge-base")
    base_sha = mb_out.strip()

    rc_mg, mg_out, _ = run_git(repo, ["rev-list", "--merges", "%s..%s" % (base_sha, local_sha)], timeout=15)
    if rc_mg == 0 and mg_out.strip():
        return finish("skipped", "has-merge-commits")

    backup_ref = _create_backup_ref(repo, branch, local_sha, cfg["backup_retention_days"], timeout)
    st["backup_ref"] = backup_ref

    new_sha, cfiles, ai_used, reason = _rebase_in_temp_worktree(
        repo, common_dir, branch, base_sha, local_sha, remote_sha, eff, timeout
    )
    if not new_sha:
        if cfiles:
            st["sticky_conflict"] = True
            st["conflict_files"] = cfiles
            st["conflict_local"] = local_sha
            st["conflict_remote"] = remote_sha
            return finish("conflict", reason or "conflict", changed=True)
        return finish("error", reason or "rebase-failed")

    _wait_barrier("Z_SYNC_BEFORE_APPLY_BARRIER")

    wt = branch_worktree(repo, branch)
    try:
        handles = _acquire_repo_locks(common_dir, with_handoff=bool(wt))
    except TimeoutError:
        return finish("skipped", "lock-busy")
    try:
        if branch_worktree(repo, branch) != wt:
            return finish("skipped", "worktree-changed")
        rc_chk, chk_out, _ = run_git(repo, ["rev-parse", "--verify", "refs/heads/" + branch], timeout=10)
        if rc_chk != 0 or chk_out.strip() != local_sha:
            return finish("skipped", "tip-changed")
        target_root = wt or repo
        target_gdir = git_dirs(wt)[0] if wt else common_dir
        if _ctx_core.recover_ctx_index_lock(target_gdir or common_dir, target_root, lock_wait=1.0):
            return finish("skipped", "index-lock-busy")
        if _ctx_core.wait_foreign_index_lock(target_gdir or common_dir, target_root, lock_wait=1.0):
            return finish("skipped", "foreign-index-lock")
        if wt:
            rc_sym, sym_out, _ = run_git(wt, ["symbolic-ref", "-q", "HEAD"], timeout=10, expected_rc=(0, 1))
            rc_hd, hd_out, _ = run_git(wt, ["rev-parse", "--verify", "HEAD"], timeout=10)
            if rc_sym != 0 or sym_out.strip() != "refs/heads/" + branch or rc_hd != 0 or hd_out.strip() != local_sha:
                return finish("skipped", "tip-changed")
            op_wt = in_progress_op(wt, target_gdir or gdir)
            if op_wt:
                return finish("skipped", "in-progress:" + op_wt)
            try:
                res = _run_git_marked_traced(
                    target_gdir or common_dir,
                    wt,
                    ["reset", "--keep", new_sha],
                    timeout,
                )
            except (subprocess.TimeoutExpired, OSError) as e:
                return finish("error", str(e))
            if res.returncode != 0:
                return finish("blocked-dirty", "reset-keep-rejected", changed=fetched)
        else:
            try:
                res = _run_git_marked_traced(
                    common_dir,
                    repo,
                    ["update-ref", "refs/heads/" + branch, new_sha, local_sha],
                    timeout,
                )
            except (subprocess.TimeoutExpired, OSError) as e:
                return finish("error", str(e))
            if res.returncode != 0:
                return finish("skipped", "tip-changed")
        st["local_sha"] = new_sha
        st["ai_resolved"] = ai_used
    finally:
        _release_repo_locks(handles)

    if eff["push"]:
        if _is_standalone_blocked(repo, common_dir, paths):
            return finish("ahead", "standalone-remote", changed=True)
        rc_p, _, err_p = run_git(repo, ["push", remote, "%s:%s" % (branch, branch)], timeout=timeout)
        if rc_p != 0:
            msg = err_p.strip().splitlines()[-1] if err_p.strip() else "push-failed"
            return finish("auth-error" if is_auth_error(err_p) else "error", msg)
        st["remote_sha"] = new_sha
        return finish("up-to-date", "rebased-ai-pushed" if ai_used else "rebased-pushed", changed=True)
    return finish("ahead", "rebased-ai" if ai_used else "rebased", changed=True)


def _batch_ls_remote(repo, remote, branches, timeout):
    refs = ["refs/heads/" + b for b in branches]
    rc, out, err = run_git(repo, ["ls-remote", "--heads", remote] + refs, timeout=timeout)
    if rc != 0:
        return {}, err or "ls-remote-failed"
    found = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[1].startswith("refs/heads/"):
            found[parts[1][len("refs/heads/"):]] = parts[0]
    return found, None


def maybe_notify(cfg, old_key, new_key, st):
    if not new_key or new_key == old_key:
        return
    title = "z-sync: %s" % os.path.basename(_ctx_compat.expand_user(st["path"]).rstrip("/\\"))
    body = "%s (%s): %s%s" % (
        st["path"],
        st["branch"],
        st["status"],
        (" - " + st["reason"]) if st.get("reason") else "",
    )
    if cfg.get("notify_desktop"):
        try:
            if sys.platform == "darwin" and shutil.which("osascript"):
                run_cmd(
                    [
                        "osascript",
                        "-e", "on run argv",
                        "-e", "display notification (item 1 of argv) with title (item 2 of argv)",
                        "-e", "end run",
                        body,
                        title,
                    ],
                    timeout=5,
                )
            elif _ctx_compat.IS_WINDOWS:
                ps = (
                    "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] > $null;"
                    "$t = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent("
                    "[Windows.UI.Notifications.ToastTemplateType]::ToastText02);"
                    "$t.GetElementsByTagName('text')[0].AppendChild($t.CreateTextNode($env:Z_SYNC_TITLE)) > $null;"
                    "$t.GetElementsByTagName('text')[1].AppendChild($t.CreateTextNode($env:Z_SYNC_BODY)) > $null;"
                    "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('z-sync').Show($t)"
                )
                run_cmd(
                    ["powershell", "-NoProfile", "-Command", ps],
                    timeout=5,
                    env=noninteractive_env({"Z_SYNC_TITLE": title, "Z_SYNC_BODY": body}),
                )
            elif shutil.which("notify-send"):
                run_cmd(["notify-send", "--", title, body], timeout=5)
        except OSError:
            pass
    nc = cfg.get("notify_cmd")
    if nc:
        env = noninteractive_env({
            "Z_SYNC_REPO": st["path"],
            "Z_SYNC_REMOTE": st["remote"],
            "Z_SYNC_BRANCH": st["branch"],
            "Z_SYNC_STATUS": st["status"],
            "Z_SYNC_REASON": st.get("reason") or "",
            "Z_SYNC_ALERT_KEY": new_key,
            "Z_SYNC_TITLE": title,
            "Z_SYNC_BODY": body,
        })
        try:
            run_cmd(list(nc), timeout=10, env=env)
        except OSError:
            pass


def run_sync(cfg, run_all=False, filter_paths=()):
    sd = state_dir()
    os.makedirs(sd, exist_ok=True)
    try:
        run_fh = _ctx_compat.acquire_lock(os.path.join(sd, "run.lock"), timeout=0.0, poll=0.01)
    except TimeoutError:
        return [], "already-running"

    try:
        now = now_ts()
        repos = cfg["repos"]
        if not repos:
            return [], ""
        filter_keys = {_ctx_compat.path_key(p) for p in filter_paths} if filter_paths else set()

        def _init_and_pick(data):
            smap = data["repos"]
            due = []
            for entry in repos:
                k = repo_key(entry["path"], entry["remote"], entry["branch"])
                if filter_keys and _ctx_compat.path_key(entry["path"]) not in filter_keys:
                    continue
                eff = effective(cfg, entry)
                st = smap.get(k)
                if st is None:
                    st = {
                        "path": entry["path"],
                        "remote": entry["remote"],
                        "branch": entry["branch"],
                        "mode": eff["mode"],
                        "push": eff["push"],
                        "status": "pending",
                        "next_due": initial_due(now, k, eff["interval_sec"]),
                        "current_interval": eff["interval_sec"],
                    }
                    smap[k] = st
                nd = float(st.get("next_due") or 0)
                if run_all or filter_keys or nd <= now:
                    due.append((nd, k, entry, copy.deepcopy(st)))
            due.sort(key=lambda x: (x[0], x[1]))
            if not run_all and not filter_keys:
                due = due[:cfg["max_per_tick"]]
            return due

        due = update_state(_init_and_pick)
        if not due:
            return [], ""

        # Group due entries by (repo, remote) so ls-remote queries each remote once.
        groups = {}
        for _, k, entry, prev_st in due:
            rp = _ctx_compat.canon_path(entry["path"])
            gk = (_ctx_compat.path_key(rp), entry["remote"])
            groups.setdefault(gk, {"repo": rp, "remote": entry["remote"], "items": []})["items"].append((k, entry, prev_st))

        host_sems = {}
        host_lock = threading.Lock()
        paths = _ctx_core.load_paths(allow_broken_data=True, quiet_overrides=True)

        def _sem_for(host):
            with host_lock:
                sem = host_sems.get(host)
                if sem is None:
                    sem = threading.Semaphore(cfg["max_parallel_per_host"])
                    host_sems[host] = sem
                return sem

        def _run_group(grp):
            rp = grp["repo"]
            remote = grp["remote"]
            branches = [e["branch"] for _, e, _ in grp["items"]]
            host = "local"
            if os.path.isdir(rp):
                rc_u, url_out, _ = run_git(rp, ["remote", "get-url", remote], timeout=10)
                if rc_u == 0:
                    host = remote_host(url_out.strip())
            sem = _sem_for(host)
            out_items = []
            with sem:
                ls_trace = []
                ls_ms = 0
                if os.path.isdir(rp) and git_dirs(rp)[0]:
                    t_ls = time.monotonic()
                    _TRACE_TLS.buf = ls_trace
                    try:
                        found, ls_err = _batch_ls_remote(rp, remote, branches, cfg["command_timeout"])
                    finally:
                        _TRACE_TLS.buf = None
                    ls_ms = int(round((time.monotonic() - t_ls) * 1000))
                else:
                    found, ls_err = {}, None
                for k, entry, prev_st in grp["items"]:
                    old_alert = prev_st.get("alert_key", "")
                    eff = effective(cfg, entry)
                    repo_trace = []
                    t_repo = time.monotonic()
                    _TRACE_TLS.buf = repo_trace
                    try:
                        new_st, changed = _sync_one(cfg, entry, prev_st, found.get(entry["branch"], ""), ls_err, paths)
                    except Exception as e:
                        new_st = copy.deepcopy(prev_st) if prev_st else {}
                        new_st.update({
                            "path": entry["path"],
                            "remote": remote,
                            "branch": entry["branch"],
                            "mode": eff["mode"],
                            "push": eff["push"],
                            "status": "error",
                            "reason": "internal-error: %s" % e,
                        })
                        new_st["alert_key"] = compute_alert_key(eff["mode"], new_st)
                        changed = False
                    finally:
                        _TRACE_TLS.buf = None
                    total_ms = ls_ms + int(round((time.monotonic() - t_repo) * 1000))
                    schedule_next(cfg, eff, new_st, now_ts(), changed, new_st["status"])
                    maybe_notify(cfg, old_alert, new_st.get("alert_key", ""), new_st)
                    status = new_st["status"]
                    reason = new_st.get("reason") or ""
                    prev_status = (prev_st or {}).get("status") or ""
                    prev_reason = (prev_st or {}).get("reason") or ""
                    is_error = status in ("error", "auth-error")
                    same_error = is_error and prev_status == status and prev_reason == reason
                    same_idle = (
                        not changed
                        and not repo_trace
                        and prev_status == status
                        and status in ("up-to-date", "behind", "ahead", "diverged", "conflict")
                    )
                    if not same_idle:
                        sha_s = _fmt_sha_summary(prev_st, new_st)
                        suffix = (" (%s)" % reason) if reason else ""
                        if same_error:
                            errs = int(new_st.get("consecutive_errors") or 1)
                            header = "%s %s/%s -> %s%s [err #%d]" % (
                                entry["path"], remote, entry["branch"], status, suffix, errs
                            )
                            log_entry(header)
                        else:
                            header = "%s %s/%s -> %s%s%s %dms" % (
                                entry["path"],
                                remote,
                                entry["branch"],
                                status,
                                suffix,
                                (" " + sha_s) if sha_s else "",
                                total_ms,
                            )
                            log_entry(header, ls_trace + repo_trace)
                    out_items.append((k, new_st))
            return out_items

        results = []
        workers = min(cfg["max_parallel"], len(groups))
        if workers <= 1:
            for grp in groups.values():
                results.extend(_run_group(grp))
        else:
            with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
                futs = [ex.submit(_run_group, grp) for grp in groups.values()]
                for fut in concurrent.futures.as_completed(futs):
                    results.extend(fut.result())

        def _commit_results(data):
            smap = data["repos"]
            for k, new_st in results:
                smap[k] = new_st
            return [st for _, st in sorted(results, key=lambda x: x[0])]

        return update_state(_commit_results), ""
    finally:
        _ctx_compat.release_lock(run_fh)


def _split_frontmatter(raw):
    lines = raw.splitlines(True)
    if not lines or lines[0].strip() != "---":
        return None, [], lines
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            return lines[0], lines[1:i], lines[i:]
    return None, [], lines


def _extract_updated(fm_lines):
    for line in fm_lines:
        if line.startswith("updated:"):
            return line.split(":", 1)[1].strip().strip("'\"")
    return ""


def _rewrite_fm(fm_lines, merged_sessions, merged_updated, eol):
    plain = [l.rstrip("\r\n") for l in fm_lines]
    out = list(plain)
    if merged_sessions is not None:
        key, _, rows, _ = _ctx_handoff.parse_sessions(out)
        block = ["sessions:"] + ["  - " + s for s in merged_sessions] if merged_sessions else ["sessions: []"]
        if key is not None:
            for i in reversed(rows):
                del out[i]
            out[key:key + 1] = block
        else:
            out.extend(block)
    if merged_updated:
        found = False
        for i, line in enumerate(out):
            if line.startswith("updated:"):
                out[i] = "updated: " + merged_updated
                found = True
                break
        if not found:
            out.append("updated: " + merged_updated)
    return [l + eol for l in out]


def merge_driver_handoff(base_path, cur_path, oth_path):
    """3-way merge HANDOFF.md: union sessions (newest 5) and take max updated, then git merge-file."""
    b_bom, b_raw = _ctx_handoff.read_raw(base_path)
    c_bom, c_raw = _ctx_handoff.read_raw(cur_path)
    o_bom, o_raw = _ctx_handoff.read_raw(oth_path)
    eol = "\r\n" if "\r\n" in c_raw else "\n"

    bf, b_fm, b_rest = _split_frontmatter(b_raw)
    cf, c_fm, c_rest = _split_frontmatter(c_raw)
    of, o_fm, o_rest = _split_frontmatter(o_raw)

    if bf and cf and of:
        _, b_sess, _, _ = _ctx_handoff.parse_sessions([l.rstrip("\r\n") for l in b_fm])
        _, c_sess, _, _ = _ctx_handoff.parse_sessions([l.rstrip("\r\n") for l in c_fm])
        _, o_sess, _, _ = _ctx_handoff.parse_sessions([l.rstrip("\r\n") for l in o_fm])
        live = set(c_sess) | set(o_sess)
        seen = set()
        merged_sess = []
        for s in b_sess + c_sess + o_sess:
            if s in live and s not in seen:
                seen.add(s)
                merged_sess.append(s)
        merged_sess = merged_sess[-5:]

        dates = [d for d in (_extract_updated(c_fm), _extract_updated(o_fm)) if re.match(r"^\d{4}-\d{2}-\d{2}$", d)]
        merged_upd = max(dates) if dates else _extract_updated(c_fm)

        b_new = bf + "".join(_rewrite_fm(b_fm, merged_sess, merged_upd, eol)) + "".join(b_rest)
        c_new = cf + "".join(_rewrite_fm(c_fm, merged_sess, merged_upd, eol)) + "".join(c_rest)
        o_new = of + "".join(_rewrite_fm(o_fm, merged_sess, merged_upd, eol)) + "".join(o_rest)
    else:
        b_new, c_new, o_new = b_raw, c_raw, o_raw

    td = tempfile.mkdtemp(prefix="z-sync-merge-")
    try:
        bt = os.path.join(td, "base")
        ct = os.path.join(td, "cur")
        ot = os.path.join(td, "oth")
        for p, txt in ((bt, b_new), (ct, c_new), (ot, o_new)):
            with open(p, "w", encoding="utf-8", errors="surrogateescape", newline="") as fh:
                fh.write(txt)
        p = subprocess.run(["git", "merge-file", "-L", "HEAD", "-L", "base", "-L", "incoming", ct, bt, ot])
        with open(ct, encoding="utf-8", errors="surrogateescape", newline="") as fh:
            merged_text = fh.read()
        bom = c_bom or b_bom or o_bom
        with open(cur_path, "w", encoding="utf-8", errors="surrogateescape", newline="") as fh:
            fh.write(bom + merged_text)
        return p.returncode
    finally:
        shutil.rmtree(td, ignore_errors=True)


def install_merge_driver(repo, z_sync_bin):
    rp = _ctx_compat.canon_path(repo)
    _, common_dir = git_dirs(rp)
    if not common_dir:
        raise ValueError("%s is not a git repository" % repo)
    if _ctx_compat.IS_WINDOWS:
        driver = '"%s" "%s" merge-driver-handoff %%O %%A %%B' % (
            sys.executable.replace("\\", "/").replace("%", "%%"),
            z_sync_bin.replace("\\", "/").replace("%", "%%"),
        )
    else:
        driver = "%s %s merge-driver-handoff %%O %%A %%B" % (
            shlex.quote(sys.executable).replace("%", "%%"),
            shlex.quote(z_sync_bin).replace("%", "%%"),
        )
    run_git(rp, ["config", "merge.z-agent-handoff.name", "z-agent HANDOFF.md frontmatter merge"], timeout=10)
    rc, _, err = run_git(rp, ["config", "merge.z-agent-handoff.driver", driver], timeout=10)
    if rc != 0:
        raise RuntimeError(err.strip() or "git config failed")
    info_dir = os.path.join(common_dir, "info")
    os.makedirs(info_dir, exist_ok=True)
    attr_path = os.path.join(info_dir, "attributes")
    rule = "**/HANDOFF.md merge=z-agent-handoff"
    existing = ""
    if os.path.isfile(attr_path):
        with open(attr_path, encoding="utf-8", errors="replace") as fh:
            existing = fh.read()
    lines = [l.rstrip("\r\n") for l in existing.splitlines()]
    if rule not in lines:
        lines.append(rule)
        _ctx_compat.write_text_lf(attr_path, "\n".join(lines) + "\n")
    return attr_path


def _seen_path(sid):
    safe = re.sub(r"[^A-Za-z0-9._-]", "_", sid).lstrip(".")[:80] or "default"
    return os.path.join(state_dir(), "seen", safe + ".json")


def _sweep_seen():
    d = os.path.join(state_dir(), "seen")
    if not os.path.isdir(d):
        return
    cutoff = now_ts() - _SEEN_TTL
    for name in os.listdir(d):
        p = os.path.join(d, name)
        try:
            if os.path.getmtime(p) < cutoff:
                os.unlink(p)
        except OSError:
            pass


def alert_line(cwd="", sid="", mark_seen=False, show_all=False):
    """Return a single-line alert summary for ctx-start / ctx-remind, or empty string."""
    sp = state_path()
    if not os.path.isfile(sp):
        return ""
    data = load_state()
    smap = data.get("repos") or {}
    if not smap:
        return ""

    cwd_key = _ctx_compat.path_key(cwd) if cwd else ""
    active = []
    for k, st in sorted(smap.items()):
        if not isinstance(st, dict):
            continue
        akey = st.get("alert_key") or compute_alert_key(st.get("mode", "ff"), st)
        if not akey:
            continue
        p = st.get("path") or ""
        pk = _ctx_compat.path_key(p) if p else ""
        is_here = bool(cwd_key and pk and (cwd_key == pk or cwd_key.startswith(pk + os.sep)))
        label = os.path.basename(_ctx_compat.expand_user(p).rstrip("/\\")) or p
        active.append((0 if is_here else 1, k, akey, label, st.get("branch", ""), st.get("status", "")))

    active.sort(key=lambda x: (x[0], x[1]))
    seen = {}
    sp_seen = _seen_path(sid) if sid else ""
    if sp_seen and not show_all:
        seen = _read_json_file(sp_seen, {})

    if show_all:
        emit = active
    else:
        emit = [item for item in active if seen.get(item[1]) != item[2]]

    if mark_seen and sp_seen:
        fresh = not os.path.exists(sp_seen)
        new_seen = {item[1]: item[2] for item in active}
        if new_seen:
            try:
                _write_json_atomic(sp_seen, new_seen)
                if fresh:
                    _sweep_seen()
            except OSError:
                pass
        elif os.path.exists(sp_seen):
            try:
                os.unlink(sp_seen)
            except OSError:
                pass

    if not emit:
        return ""
    parts = ["%s (%s): %s" % (label, br, status) for _, _, _, label, br, status in emit[:3]]
    if len(emit) > 3:
        parts.append("+%d more" % (len(emit) - 3))
    noun = "issue" if len(emit) == 1 else "issues"
    return "- Sync: %d %s — %s (run z-sync status)" % (len(emit), noun, "; ".join(parts))
