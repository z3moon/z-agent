#!/usr/bin/env bash
# Shared helper library for ctx-* scripts. Sourced, not executed directly.
#
# External extensions source this file and call `ctx_resolve_ctx [topic]` in a subshell, then read
# CTX_DIR (active worktree or topic directory) and CTX_DATA (context repo root). Keep CTX_DATA named
# as-is, send warnings and errors only to stderr, and print nothing to stdout when sourced or called.

# Code lives next to this file. Context and strategy data live behind gitignored .context and .strategy symlinks.
CTX_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CTX_CODE="$(dirname "$CTX_BIN")"

die() { printf 'ctx: %s\n' "$*" >&2; exit 1; }

# Test overrides must announce themselves so storage paths do not shift silently.
if [ -n "${Z_AGENT_CONTEXT-}" ]; then
  CTX_DATA="$Z_AGENT_CONTEXT"
  printf 'ctx: context location overridden by Z_AGENT_CONTEXT=%s (for testing)\n' "$CTX_DATA" >&2
elif [ -L "$CTX_CODE/.context" ] || [ -e "$CTX_CODE/.context" ]; then
  # Stop on a broken .context symlink so writes do not fall back into the code repo.
  CTX_DATA="$(cd "$CTX_CODE/.context" 2>/dev/null && pwd -P)" || [ -n "${CTX_ALLOW_BROKEN_DATA-}" ] \
    || die "$CTX_CODE/.context is a broken symlink ($(readlink "$CTX_CODE/.context")).
  If the context repo moved, ask the user for its path and run $CTX_BIN/ctx-setup --context <path>."
else
  CTX_DATA="$CTX_CODE"
fi
if [ -n "${Z_AGENT_STRATEGY-}" ]; then
  CTX_STRATEGY="$Z_AGENT_STRATEGY"
  printf 'ctx: strategy location overridden by Z_AGENT_STRATEGY=%s (for testing)\n' "$CTX_STRATEGY" >&2
else
  # Readers check for files directly, so keeping this path when no symlink exists is safe.
  CTX_STRATEGY="$CTX_CODE/.strategy"
fi
CTX_WS_ROOT="$CTX_DATA/workspaces"

ctx_worktree_root() {
  git rev-parse --show-toplevel 2>/dev/null || die "not inside a git worktree."
}

# Only linked worktrees have distinct git-dir and common-dir. Testing .git as a file cannot separate submodules.
CTX_GIT_DUBIOUS=""
ctx_is_linked_worktree() {
  local out gitdir common rc=0 err
  CTX_GIT_DUBIOUS=""
  out="$(git rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    # Re-run only when git fails so healthy repos never pay a second rev-parse.
    err="$(LC_ALL=C git rev-parse --path-format=absolute --git-dir 2>&1 >/dev/null || true)"
    case "$err" in
      *"dubious ownership"*) CTX_GIT_DUBIOUS="$err" ;;
    esac
    return 1
  fi
  gitdir="${out%%$'\n'*}"
  common="${out#*$'\n'}"
  [ "$gitdir" != "$common" ]
}

# Map any checkout or worktree to its main repository path.
ctx_main_repo() {
  local common
  common="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  # Regular clones end in /.git while bare repos use common-dir itself.
  case "$common" in
    */.git) dirname "$common" ;;
    *) printf '%s\n' "$common" ;;
  esac
}

# Run git on the main repo using --git-dir for bare repos to satisfy safe.bareRepository=explicit.
ctx_git_repo() {
  local repo="$1"
  shift
  if [ -e "$repo/.git" ]; then
    git -C "$repo" "$@"
  else
    git --git-dir="$repo" "$@"
  fi
}

# Derive a workspace name from a path. Keep rules in sync with AGENTS.md.
ctx_path_workspace() {
  # Fast path for an existing ASCII workspace to avoid Python startup.
  if [ -d "$1" ]; then
    local LC_ALL=C real home rel base wj js rest p preal ws=$' \t\r\n'
    real="$(cd "$1" 2>/dev/null && pwd -P)" || real=""
    home="$(cd ~ 2>/dev/null && pwd -P)" || home=""
    if [ -n "$real" ] && [ -n "$home" ] && [ "$home" != "/" ] && [ "$real" != "$home" ] && [ "$real" != "/" ]; then
      case "$real/" in
        "$home/"*) rel="${real#"$home/"}" ;;
        *) rel="${real#/}" ;;
      esac
      case "$rel" in
        ""|*[!A-Za-z0-9._/-]*) ;;
        *)
          base="${rel//\//-}"
          while [ "${base#.}" != "$base" ]; do base="${base#.}"; done
          wj="$CTX_WS_ROOT/$base/workspace.json"
          if [ -n "$base" ] && [ ! -L "$CTX_WS_ROOT/$base" ] && [ -f "$wj" ]; then
            js="$(<"$wj")"
            p=""
            case "$js" in
              *'"path"'*)
                rest="${js#*\"path\"}"
                rest="${rest#"${rest%%[!$ws]*}"}"
                case "$rest" in
                  :*)
                    rest="${rest#:}"
                    rest="${rest#"${rest%%[!$ws]*}"}"
                    case "$rest" in
                      '"'*)
                        rest="${rest#\"}"
                        p="${rest%%\"*}"
                        case "$p" in ""|*\\*) p="" ;; esac ;;
                    esac ;;
                esac ;;
            esac
            if [ -n "$p" ]; then
              case "$p" in "~") p="$home" ;; "~/"*) p="$home/${p#\~/}" ;; esac
              preal="$(cd "$p" 2>/dev/null && pwd -P)" || preal=""
              if [ "$preal" = "$real" ]; then
                printf '%s\n' "$base"
                return 0
              fi
            fi
          fi ;;
      esac
    fi
  fi
  python3 - "$1" "$CTX_WS_ROOT" <<'PY'
import json, os, re, sys, unicodedata
path, ws_root = sys.argv[1:3]
real = unicodedata.normalize("NFC", os.path.realpath(path))
home = os.path.join(unicodedata.normalize("NFC", os.path.realpath(os.path.expanduser("~"))), "")
rel = real[len(home):] if (real + "/").startswith(home) else real.lstrip("/")
base = re.sub(r"[^A-Za-z0-9._-]", "_", rel.replace("/", "-")).lstrip(".")
if not base:
    sys.exit("ctx: cannot derive workspace name; ~ and / cannot be workspaces: " + path)


def owner(name):
    d = os.path.join(ws_root, name)
    if os.path.islink(d) or not os.path.isfile(os.path.join(d, "workspace.json")):
        return None
    with open(os.path.join(d, "workspace.json"), encoding="utf-8-sig", errors="replace") as f:
        p = json.load(f).get("path", "")
    return unicodedata.normalize("NFC", os.path.realpath(os.path.expanduser(p))) if p else None


names = sorted(os.listdir(ws_root)) if os.path.isdir(ws_root) else []
for name in names:
    if re.match(re.escape(base) + r"(-[0-9]+)?$", name) and owner(name) == real:
        print(name)
        sys.exit(0)
# Treat directories without workspace.json and symlinks as occupied.
n, name = 1, base
while os.path.lexists(os.path.join(ws_root, name)):
    n += 1
    name = "%s-%d" % (base, n)
print(name)
PY
}

# Resolve a symlinked workspace name to its real directory so git pathspecs work.
ctx_ws_real() {
  if [ -L "$CTX_WS_ROOT/$1" ]; then
    basename "$(readlink -f "$CTX_WS_ROOT/$1")"
  else
    printf '%s\n' "$1"
  fi
}

ctx_workspace_name() {
  local repo name
  repo="$(ctx_main_repo "$1")" || return 1
  name="$(ctx_path_workspace "$repo")" || return 1
  ctx_ws_real "$name"
}

# Read a workspace.json field (path or main_branch).
ctx_workspace_get() {
  python3 - "$CTX_WS_ROOT/$1/workspace.json" "$2" <<'PY'
import json, os, sys
path, key = sys.argv[1:3]
if os.path.isfile(path):
    with open(path, encoding="utf-8-sig", errors="replace") as f:
        print(json.load(f).get(key, ""))
PY
}

# Match _ctx_strategy._scalar on bare or quoted values with trailing `#` comments.
_ctx_fm_val() {
  local v="$1" ws=$' \t\r' sp=$' \t'
  v="${v#"${v%%[!$ws]*}"}"
  v="${v%"${v##*[!$ws]}"}"
  case "$v" in
    \"*\"*)
      v="${v#\"}"
      v="${v%%\"*}" ;;
    \'*\'*)
      v="${v#\'}"
      v="${v%%\'*}" ;;
    '#'*)
      v="" ;;
    *)
      v="${v%%[$sp]#*}"
      v="${v%"${v##*[!$ws]}"}" ;;
  esac
  _CTX_FM_VAL="$v"
}

_ctx_fm_read() {
  local line trim first=1 prefix="$1:" ws=$' \t\r' _CTX_FM_VAL=""
  while IFS= read -r line || [ -n "$line" ]; do
    [ "$first" -eq 0 ] || line="${line#$'\xef\xbb\xbf'}"
    trim="${line#"${line%%[!$ws]*}"}"
    trim="${trim%"${trim##*[!$ws]}"}"
    if [ "$first" -eq 1 ]; then
      [ "$trim" = "---" ] || return 0
      first=0
      continue
    fi
    [ "$trim" != "---" ] || return 0
    case "$line" in
      "$prefix"*)
        _ctx_fm_val "${line#"$prefix"}"
        printf '%s\n' "$_CTX_FM_VAL"
        return 0 ;;
    esac
  done
}

ctx_fm_get() {
  _ctx_fm_read "$2" < "$1"
}

ctx_fm_set() {
  python3 - "$1" "$2" "$3" "$CTX_DATA" "$CTX_BIN" <<'PY'
import sys
path, key, value, data, bin_dir = sys.argv[1:6]
sys.path.insert(0, bin_dir)
import _ctx_handoff  # noqa: E402
# Share ctx-session's lock so a stamp and a new session ID never overwrite each other.
_ctx_handoff.lock(data)
bom, raw = _ctx_handoff.read_raw(path)
lines = raw.splitlines(True)
if not lines or lines[0].strip() != "---":
    sys.exit("ctx: missing frontmatter: " + path)
for i, line in enumerate(lines[1:], start=1):
    if line.strip() == "---":
        sys.exit("ctx: key not found: " + key)
    if line.startswith(key + ":"):
        eol = "\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
        lines[i] = "%s: %s%s" % (key, value, eol)
        break
else:
    sys.exit("ctx: unclosed frontmatter: " + path)
_ctx_handoff.write(path, bom + "".join(lines))
PY
}

# Match a value in a newline-separated list without piping to grep, which triggers SIGPIPE under pipefail.
ctx_list_has() {
  case $'\n'"$1"$'\n' in
    *$'\n'"$2"$'\n'*) return 0 ;;
  esac
  return 1
}

# Reject git's hostname-guessed identity while still accepting GIT_AUTHOR_* env vars.
ctx_has_git_identity() {
  git -C "$CTX_DATA" -c user.useConfigOnly=true var GIT_AUTHOR_IDENT >/dev/null 2>&1 \
    && git -C "$CTX_DATA" -c user.useConfigOnly=true var GIT_COMMITTER_IDENT >/dev/null 2>&1
}

# Call before mutating files so missing identity does not leave partial state on disk.
ctx_require_git_identity() {
  ctx_has_git_identity || die "git user.name / user.email is not configured, so commits cannot be created.
  Ask the user for their name, email, and scope (this repo only / global), configure them, and retry.
    this repo: git -C $CTX_DATA config user.name '<name>' && git -C $CTX_DATA config user.email '<email>'
    global   : git config --global user.name '<name>' && git config --global user.email '<email>'"
}

# Use a relative hooksPath when code and data share one repo so moving the clone keeps hooks working.
ctx_hooks_path() {
  if [ "$CTX_DATA" = "$CTX_CODE" ]; then echo .githooks; else echo "$CTX_CODE/.githooks"; fi
}

# Keep compiled-output excludes in info/exclude rather than the code repo's .gitignore.
CTX_DATA_EXCLUDES='*.o
*.obj
*.a
*.so
*.dylib
*.dll
*.exe
*.pyc
*.class'

# Pending marker lives under .git/ctx-pending so incomplete bootstraps are never committed.
ctx_pending_path() {
  printf '%s/.git/ctx-pending/%s/%s\n' "$CTX_DATA" "$1" "$2"
}

# Returns ok, unset, stale (another or moved z-agent clone's .githooks), or custom.
ctx_hooks_state() {
  local want cur local_cur cur_path want_path
  want="$(ctx_hooks_path)"
  cur="$(git -C "$CTX_DATA" config core.hooksPath 2>/dev/null || true)"
  if [ "$cur" = "$want" ]; then
    echo ok
    return 0
  fi
  [ -n "$cur" ] || { echo unset; return 0; }
  case "$cur" in
    "~"|"~/"*) cur_path="$HOME${cur#\~}" ;;
    /*) cur_path="$cur" ;;
    *) cur_path="$CTX_DATA/$cur" ;;
  esac
  want_path="$CTX_CODE/.githooks"
  if [ -d "$cur_path" ] && [ -d "$want_path" ] \
      && [ "$(cd "$cur_path" 2>/dev/null && pwd -P)" = "$(cd "$want_path" 2>/dev/null && pwd -P)" ]; then
    echo ok
    return 0
  fi
  local_cur="$(git -C "$CTX_DATA" config --local core.hooksPath 2>/dev/null || true)"
  if [ -n "$local_cur" ] && [ "$local_cur" = "$cur" ]; then
    case "$local_cur" in
      .githooks|*/.githooks)
        if [ ! -e "$cur_path" ] || [ -f "$(dirname "$cur_path")/bin/ctx-init" ]; then
          echo stale
          return 0
        fi ;;
    esac
  fi
  echo custom
}

ctx_excludes_wired() {
  local line ex="$CTX_DATA/.git/info/exclude" content
  [ -r "$ex" ] || return 1
  content="$(<"$ex")"
  while IFS= read -r line; do
    ctx_list_has "$content" "$line" || return 1
  done <<<"$CTX_DATA_EXCLUDES"
}

ctx_wire_excludes() {
  local line ex="$CTX_DATA/.git/info/exclude" content=""
  mkdir -p "$(dirname "$ex")"
  [ ! -r "$ex" ] || content="$(<"$ex")"
  while IFS= read -r line; do
    ctx_list_has "$content" "$line" || printf '%s\n' "$line" >>"$ex"
  done <<<"$CTX_DATA_EXCLUDES"
}

ctx_data_wired() {
  [ "$(ctx_hooks_state)" = ok ] && ctx_excludes_wired
}

# Set core.hooksPath only when unset or pointing at another or moved clone's .githooks.
ctx_wire_data_repo() {
  case "$(ctx_hooks_state)" in
    unset|stale) git -C "$CTX_DATA" config core.hooksPath "$(ctx_hooks_path)" ;;
  esac
  ctx_wire_excludes
}

# Describe configured remotes when standalone mode stores context in the code repo.
ctx_standalone_remote() {
  [ "$CTX_DATA" = "$CTX_CODE" ] && [ -e "$CTX_DATA/.git" ] || return 1
  local remotes first="" url="" count=0 r
  remotes="$(git -C "$CTX_DATA" remote 2>/dev/null || true)"
  [ -n "$remotes" ] || return 1
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    count=$((count + 1))
    [ "$r" != origin ] || first="$r"
    [ -n "$first" ] || first="$r"
  done <<<"$remotes"
  [ -n "$first" ] || return 1
  url="$(git -C "$CTX_DATA" remote get-url "$first" 2>/dev/null || true)"
  if [ "$count" -gt 1 ]; then
    printf '%s%s (+%d more)\n' "$first" "${url:+ ($url)}" "$((count - 1))"
  else
    printf '%s%s\n' "$first" "${url:+ ($url)}"
  fi
}

# Warn on stderr before writing context into a standalone code repo with a remote.
ctx_warn_standalone_remote() {
  [ -z "${CTX_NO_STANDALONE_WARN-}" ] || return 0
  local remote
  remote="$(ctx_standalone_remote)" || return 0
  printf 'ctx: warning: context is stored in the code repo (%s), which has git remote %s. Private context commits could be pushed there. Separate it with: %s/ctx-setup --context <path>\n' \
    "$CTX_CODE" "$remote" "$CTX_BIN" >&2
}

# Scoped commit (ctx_git_commit_scoped <repo-rel-path> <message> [extra-paths...]).
# Multiple worktree sessions share one data repo and index, so both add and commit take pathspecs
# and serialize via fcntl.flock (flock(1) is missing on macOS; kernel releases on crash).
# Paths go to git as literal pathspecs, so a name with * or ? cannot match another context's files.
# Acquire this lock only here so nested script calls cannot deadlock.
ctx_git_commit_scoped() {
  [ -d "$CTX_DATA/.git" ] || die "$CTX_DATA is not a git repo."
  ctx_require_git_identity
  ctx_warn_standalone_remote

  python3 - "$CTX_DATA" "$@" <<'PY'
import fcntl, os, subprocess, sys, time

root, scope, msg = sys.argv[1:4]
scopes = [":(literal)" + p for p in [scope] + sys.argv[4:]]
git = ["git", "-C", root]
git_dir = os.path.join(root, ".git")
index_lock = os.path.join(git_dir, "index.lock")
marker = os.path.join(git_dir, "ctx-git.in-progress")
try:
    lock_wait = float(os.environ.get("CTX_INDEX_LOCK_WAIT", "2"))
    if lock_wait < 0:
        lock_wait = 2.0
except ValueError:
    lock_wait = 2.0


def pid_alive(pid):
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def remove_quiet(path):
    try:
        os.unlink(path)
        return True
    except OSError:
        return False


def lock_matches_marker(m_mtime):
    try:
        l_mtime = os.stat(index_lock).st_mtime
    except OSError:
        return False
    return (m_mtime - 2.0) <= l_mtime <= (m_mtime + 60.0)


def read_marker_pid():
    try:
        with open(marker) as mf:
            for line in mf:
                if line.startswith("git_pid="):
                    return int(line.split("=", 1)[1].strip())
    except (OSError, ValueError):
        pass
    return 0


def recover_ctx_lock():
    if not os.path.exists(marker):
        return
    try:
        m_mtime = os.stat(marker).st_mtime
    except OSError:
        return
    git_pid = read_marker_pid()
    if git_pid:
        end = time.time() + lock_wait
        while pid_alive(git_pid):
            if time.time() >= end:
                sys.exit("ctx: git process %d from a previous ctx commit is still running in %s. Retry shortly." % (git_pid, root))
            time.sleep(0.1)
    elif os.path.exists(index_lock):
        # Wait briefly in case a prior run died right after Popen before writing git_pid.
        end = time.time() + min(lock_wait, 0.5)
        while os.path.exists(index_lock) and time.time() < end:
            time.sleep(0.1)
    if os.path.exists(index_lock) and lock_matches_marker(m_mtime):
        if remove_quiet(index_lock):
            sys.stderr.write("ctx: removed stale index.lock from an interrupted ctx commit\n")
    if git_pid:
        remove_quiet(os.path.join(git_dir, "next-index-%d.lock" % git_pid))
    remove_quiet(marker)


def wait_foreign_lock():
    if not os.path.exists(index_lock):
        return
    end = time.time() + lock_wait
    while os.path.exists(index_lock) and time.time() < end:
        time.sleep(0.1)
    if os.path.exists(index_lock):
        sys.exit("ctx: %s exists (not from an interrupted ctx commit).\n"
                 "  Another git process may be running in %s. Wait for it to finish, or if no git process is running, remove the stale lock and retry:\n"
                 "    rm -f %s" % (index_lock, root, index_lock))


def run_git_locked(args, check=True):
    with open(marker, "w") as mf:
        mf.write("parent=%d\n" % os.getpid())
    m_mtime = os.stat(marker).st_mtime
    p = subprocess.Popen(git + args)
    with open(marker, "w") as mf:
        mf.write("parent=%d\ngit_pid=%d\n" % (os.getpid(), p.pid))
    m_mtime = os.stat(marker).st_mtime
    rc = p.wait()
    if rc < 0:
        # Remove lock files left by our child git when a fatal signal killed it.
        if lock_matches_marker(m_mtime):
            remove_quiet(index_lock)
        remove_quiet(os.path.join(git_dir, "next-index-%d.lock" % p.pid))
    remove_quiet(marker)
    if check and rc != 0:
        raise subprocess.CalledProcessError(rc, git + args)
    return rc


with open(root + "/.git/ctx.lock", "w") as lock:
    deadline = time.time() + 30
    while True:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            break
        except OSError:
            if time.time() > deadline:
                sys.exit("ctx: another ctx command has held the lock for over 30s (%s/.git/ctx.lock).\n"
                         "  Another worktree session may be saving. Retry shortly, and report to the user if it persists." % root)
            time.sleep(0.2)
    try:
        recover_ctx_lock()
        status = subprocess.run(git + ["--no-optional-locks", "status", "--porcelain", "--"] + scopes, check=True,
                                stdout=subprocess.PIPE, universal_newlines=True).stdout
        if not status.strip():
            print("ctx-save: no changes (%s)" % scope)
        else:
            wait_foreign_lock()
            committed = False
            try:
                run_git_locked(["add", "-A", "--"] + scopes)
                # Staging can cancel out a prior staged add or edit, so skip commit when nothing differs.
                diff = subprocess.run(git + ["diff", "--cached", "--quiet", "--"] + scopes)
                if diff.returncode == 0:
                    print("ctx-save: no changes (%s)" % scope)
                elif diff.returncode == 1:
                    run_git_locked(["commit", "-q", "-m", msg, "--"] + scopes)
                    committed = True
                else:
                    raise subprocess.CalledProcessError(diff.returncode, diff.args)
            except subprocess.CalledProcessError:
                # Unstage under the lock so a rejected commit leaves the shared index as it was.
                run_git_locked(["reset", "-q", "--"] + scopes, check=False)
                raise
            if committed:
                head = subprocess.run(git + ["log", "-1", "--format=%h %s"], check=True,
                                      stdout=subprocess.PIPE, universal_newlines=True).stdout
                print("ctx-save: " + head.strip())
    except subprocess.CalledProcessError as e:
        # Git already printed the error to stderr.
        sys.exit(e.returncode)
PY
}

# Stop before a move when uncommitted files under repo-relative path $1 exceed .githooks/pre-commit's
# 5MB limit, whose rejection would otherwise come after the move. $2 names the commit in the message.
ctx_check_big_files() {
  local big
  big="$(python3 - "$CTX_DATA" "$1" <<'PY'
import os, subprocess, sys
root, rel = sys.argv[1:3]
p = subprocess.run(["git", "-C", root, "--no-optional-locks", "status", "--porcelain", "-z", "-uall", "--", ":(literal)" + rel],
                   stdout=subprocess.PIPE)
if p.returncode:
    sys.exit(p.returncode)
recs = p.stdout.split(b"\0")
i = 0
while i < len(recs):
    rec, i = recs[i], i + 1
    if len(rec) < 4:
        continue
    # A rename or copy record is followed by its source path.
    if rec[:1] in (b"R", b"C") or rec[1:2] in (b"R", b"C"):
        i += 1
    path = os.path.join(root.encode(), rec[3:])
    if os.path.isfile(path) and os.path.getsize(path) > 5 * 1024 * 1024:
        print(rec[3:].decode("utf-8", "replace"))
PY
)" || exit 1
  [ -z "$big" ] || die "files over the 5MB commit limit would go into the $2 commit. Move them out of the context (workfiles/ is committed too; keep only a summary or compressed copy), then retry.
$(sed 's/^/  /' <<<"$big")"
}

# Set CTX_WS_FILES to workspace $1's top-level files that git tracks or would add (git add refuses an ignored path).
ctx_ws_files() {
  local p
  CTX_WS_FILES=()
  while IFS= read -r -d '' p; do
    case "${p#"workspaces/$1/"}" in */*) ;; *) CTX_WS_FILES+=("$p") ;; esac
  done < <(git -C "$CTX_DATA" ls-files -z --cached --others --exclude-standard -- ":(literal)workspaces/$1/")
}

# Hold an exclusive lock on file $1 until ctx_unlock or exit.
# flock belongs to the open file, so fd 9 keeps it after python exits and the kernel drops it if this process dies.
ctx_lock() {
  exec 9>"$1"
  python3 - "$1" <<'PY' || exit 1
import fcntl, sys, time

deadline = time.time() + 30
while True:
    try:
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except BlockingIOError:
        if time.time() > deadline:
            sys.exit("ctx: another ctx command has held %s for over 30s.\n"
                     "  Another session may be starting. Retry shortly, and report to the user if it persists." % sys.argv[1])
        time.sleep(0.05)
PY
}

ctx_unlock() {
  exec 9>&-
}

# True when $1 is <base>-<N> for integer N >= 2.
ctx_is_kept_name() {
  case "${1#"$2"-}" in
    "$1"|""|*[!0-9]*|0*|1) return 1 ;;
    *) return 0 ;;
  esac
}

# Set CTX_MATCH_WT and CTX_MATCH_BRANCH for worktree HANDOFF $1 against checkout $2 (real $3, host $4, branch $5).
# Returns 1 for missing files and dir-mode topics.
ctx_match_handoff() {
  local h="$1" wt="$2" real="$3" host="$4" cur="$5"
  local line trim first=1 on="" item p b="" ws=$' \t\r' _CTX_FM_VAL=""
  CTX_MATCH_WT="" CTX_MATCH_BRANCH=""
  [ -f "$h" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    [ "$first" -eq 0 ] || line="${line#$'\xef\xbb\xbf'}"
    line="${line%$'\r'}"
    trim="${line#"${line%%[!$ws]*}"}"
    trim="${trim%"${trim##*[!$ws]}"}"
    if [ "$first" -eq 1 ]; then
      [ "$trim" = "---" ] || return 1
      first=0
      continue
    fi
    [ "$trim" != "---" ] || break
    case "$line" in
      topic:*)
        _ctx_fm_val "${line#topic:}"
        [ -z "$_CTX_FM_VAL" ] || return 1
        on="" ;;
      branch:*)
        _ctx_fm_val "${line#branch:}"
        b="$_CTX_FM_VAL"
        on="" ;;
      worktrees:*) on=1 ;;
      [[:space:]]*)
        if [ -n "$on" ] && [ -z "$CTX_MATCH_WT" ]; then
          case "$trim" in
            "- "*)
              _ctx_fm_val "${trim#- }"
              item="$_CTX_FM_VAL"
              case "$item" in
                *": "*)
                  if [ "${item%%: *}" = "$host" ]; then
                    p="${item#*: }"
                    p="${p#"${p%%[!$ws]*}"}"
                    p="${p%"${p##*[!$ws]}"}"
                    case "$p" in "~") p="$HOME" ;; "~/"*) p="$HOME/${p#\~/}" ;; esac
                    if [ "$p" = "$wt" ] || [ "$(cd "$p" 2>/dev/null && pwd -P)" = "$real" ]; then
                      CTX_MATCH_WT=1
                    fi
                  fi ;;
              esac ;;
          esac
        fi ;;
      ""|'#'*) ;;
      *) on="" ;;
    esac
  done < "$h"
  [ -n "$cur" ] && [ "$b" = "$cur" ] && CTX_MATCH_BRANCH=1
  return 0
}

# Local out-of-tree binding registry for worktree and dir-mode contexts (never committed).
ctx_links_file() {
  printf '%s/.local/state/z-agent/links.json\n' "$HOME"
}

ctx_link_get() {
  [ -f "$(ctx_links_file)" ] || return 0
  python3 "$CTX_BIN/_ctx_links.py" get "$@" 2>/dev/null || true
}

ctx_link_has() {
  [ -f "$(ctx_links_file)" ] || return 1
  python3 "$CTX_BIN/_ctx_links.py" has "$@" 2>/dev/null
}

# Populate CTX_WS, CTX_BRANCH_DIR, CTX_WS_DIR, CTX_DIR, CTX_WORKTREE, and CTX_MAIN_REPO for a linked worktree.
ctx_resolve() {
  local out gitdir rest common base t n parent pws wsr d dn pf need_link="" lf lf_body=""
  local has_kept="" host="" real="" cur="" best="" best_score=0 best_num=0 score num
  out="$(git rev-parse --path-format=absolute --git-dir --git-common-dir --show-toplevel 2>/dev/null)" \
    || die "not a linked worktree: $PWD
  agent-context is only used in git worktrees."
  gitdir="${out%%$'\n'*}"
  rest="${out#*$'\n'}"
  common="${rest%%$'\n'*}"
  CTX_WORKTREE="${rest#*$'\n'}"
  [ "$gitdir" != "$common" ] || die "not a linked worktree: $PWD
  agent-context is only used in git worktrees."
  case "$common" in
    */.git) CTX_MAIN_REPO="${common%/.git}" ;;
    *) CTX_MAIN_REPO="$common" ;;
  esac
  CTX_WS="$(ctx_path_workspace "$CTX_MAIN_REPO")" || exit 1
  CTX_WS="$(ctx_ws_real "$CTX_WS")"
  base="$(basename "$CTX_WORKTREE")"
  CTX_BRANCH_DIR="$base"
  CTX_WS_DIR="$CTX_WS_ROOT/$CTX_WS"
  # Skip Python lookup on the common path when no kept <base>-N context or pending bootstrap exists.
  ctx_is_ascii_id "$base" || need_link=1
  if [ -z "$need_link" ] && [ -d "$CTX_WS_DIR" ]; then
    for d in "$CTX_WS_DIR/$base"-*; do
      [ -f "$d/HANDOFF.md" ] && { need_link=1; break; }
    done
  fi
  if [ -z "$need_link" ] && [ -d "$CTX_DATA/.git/ctx-pending/$CTX_WS" ]; then
    for pf in "$CTX_DATA/.git/ctx-pending/$CTX_WS/$base" "$CTX_DATA/.git/ctx-pending/$CTX_WS/$base"-*; do
      [ -f "$pf" ] && { need_link=1; break; }
    done
  fi
  if [ -z "$need_link" ]; then
    lf="$(ctx_links_file)"
    if [ -f "$lf" ] && [ -r "$lf" ]; then
      lf_body="$(<"$lf")"
      case "$lf_body" in *"/$base-"*) need_link=1 ;; esac
    fi
  fi
  if [ -n "$need_link" ]; then
  t="$(ctx_link_get "$CTX_WORKTREE" worktree)"
  if [ -n "$t" ]; then
    t="${t%/}"
    n="${t##*/}"
    if ctx_is_kept_name "$n" "$base"; then
      parent="${t%/*}"
      parent="${parent%/}"
      wsr="$(cd "$CTX_WS_DIR" 2>/dev/null && pwd -P)" || wsr=""
      if [ -d "$parent" ]; then
        if [ -n "$wsr" ] && [ "$(cd "$parent" 2>/dev/null && pwd -P)" = "$wsr" ]; then
          CTX_BRANCH_DIR="$n"
        elif [ ! -d "$t" ]; then
          die "broken binding for $CTX_WORKTREE points to $t ($n), which does not match workspace $CTX_WS.
  Leaving it untouched instead of redirecting to $base.
  Run ctx-init --prune and ctx-start again if you want to reattach."
        fi
      else
        # Old parent disappeared (for example after moving the data repo), so match by workspace name.
        pws="${parent##*/}"
        if [ "$pws" = "$CTX_WS" ]; then
          CTX_BRANCH_DIR="$n"
        else
          die "broken binding for $CTX_WORKTREE points to $t ($n), which does not match workspace $CTX_WS.
  Leaving it untouched instead of redirecting to $base.
  Run ctx-init --prune and ctx-start again if you want to reattach."
        fi
      fi
    fi
  elif [ -d "$CTX_WS_DIR" ]; then
    # Resume this checkout's unfinished bootstrap before scoring kept HANDOFFs.
    for d in "$CTX_WS_DIR/$base" "$CTX_WS_DIR/$base"-*; do
      [ -f "$d/HANDOFF.md" ] || continue
      dn="${d##*/}"
      pf="$(ctx_pending_path "$CTX_WS" "$dn")"
      [ -f "$pf" ] || continue
      if [ "$dn" != "$base" ] && ! ctx_is_kept_name "$dn" "$base"; then
        continue
      fi
      [ -z "$(ctx_fm_get "$d/HANDOFF.md" topic)" ] || continue
      if [ "$(<"$pf")" = "$CTX_WORKTREE" ]; then
        best="$dn"
        break
      fi
    done
    if [ -n "$best" ]; then
      CTX_BRANCH_DIR="$best"
    else
      # Without a local binding, look up kept <name>-N contexts from HANDOFF.
      for d in "$CTX_WS_DIR/$base"-*; do
        [ -f "$d/HANDOFF.md" ] || continue
        if ctx_is_kept_name "${d##*/}" "$base"; then
          has_kept=1
          break
        fi
      done
      if [ -n "$has_kept" ]; then
        host="$(hostname)"
        real="$(cd "$CTX_WORKTREE" && pwd -P)"
        cur="$(git -C "$CTX_WORKTREE" symbolic-ref --short -q HEAD 2>/dev/null)" || cur=""
        for d in "$CTX_WS_DIR/$base" "$CTX_WS_DIR/$base"-*; do
          [ -f "$d/HANDOFF.md" ] || continue
          dn="${d##*/}"
          [ ! -f "$(ctx_pending_path "$CTX_WS" "$dn")" ] || continue
          if [ "$dn" = "$base" ]; then
            num=0
          elif ctx_is_kept_name "$dn" "$base"; then
            num="${dn#"$base"-}"
          else
            continue
          fi
          ctx_match_handoff "$d/HANDOFF.md" "$CTX_WORKTREE" "$real" "$host" "$cur" || continue
          score=0
          [ -z "$CTX_MATCH_WT" ] || score=$((score + 2))
          [ -z "$CTX_MATCH_BRANCH" ] || score=$((score + 1))
          if [ "$score" -gt "$best_score" ] || { [ "$score" -eq "$best_score" ] && [ "$score" -gt 0 ] && [ "$num" -gt "$best_num" ]; }; then
            best="$dn" best_score="$score" best_num="$num"
          fi
        done
        [ -z "$best" ] || CTX_BRANCH_DIR="$best"
      fi
    fi
  fi
  fi
  CTX_DIR="$CTX_WS_DIR/$CTX_BRANCH_DIR"
}

ctx_free_name() {
  local n=1 name="$2"
  while [ -e "$1/$name" ] || [ -L "$1/$name" ]; do
    n=$((n + 1))
    name="$2-$n"
  done
  printf '%s\n' "$name"
}

# Classify an existing entry occupying a new worktree's name as worktree, topic, or other,
# or resume when it is an unfinished bootstrap of checkout $2.
ctx_same_name() {
  local parent ws name pf
  [ -e "$1" ] || [ -L "$1" ] || return 0
  parent="${1%/*}"
  ws="${parent##*/}"
  name="${1##*/}"
  pf="$(ctx_pending_path "$ws" "$name")"
  if [ ! -f "$1/HANDOFF.md" ]; then
    echo other
  elif [ -n "$(ctx_fm_get "$1/HANDOFF.md" topic)" ]; then
    echo topic
  elif [ -f "$pf" ] && [ "$(<"$pf")" = "$2" ]; then
    echo resume
  else
    echo worktree
  fi
}

# Print archives (_archive/<name>, <name>-*) whose worktrees entry or branch matches checkout $3,
# so a fresh bootstrap asks first instead of hiding their history.
ctx_archived() {
  local d host="" real="" cur=""
  for d in "$1/_archive/$2" "$1/_archive/$2"-*; do
    [ -f "$d/HANDOFF.md" ] || continue
    if [ -z "$host" ]; then
      host="$(hostname)"
      real="$(cd "$3" && pwd -P)"
      cur="$(git -C "$3" symbolic-ref --short -q HEAD 2>/dev/null)" || cur=""
    fi
    ctx_match_handoff "$d/HANDOFF.md" "$3" "$real" "$host" "$cur" || continue
    if [ -n "$CTX_MATCH_WT$CTX_MATCH_BRANCH" ]; then
      printf '%s\n' "$d"
    fi
  done
  return 0
}

# Target directory for dir mode (repo root for git, current directory otherwise).
ctx_dir_root() {
  git rev-parse --show-toplevel 2>/dev/null && return 0
  ! git rev-parse --path-format=absolute --git-dir >/dev/null 2>&1 || die "git directory without a working tree (bare repo or inside .git): $PWD"
  pwd -P
}

# Fast check for any active local binding above $1 so plain skips avoid Python startup when links.json is absent.
ctx_has_ancestor_link() {
  [ -f "$(ctx_links_file)" ] && python3 "$CTX_BIN/_ctx_links.py" has-ancestor "$1" 2>/dev/null
}

# Walk ancestors above $2 for active local bindings (mode "warn" for ctx-start, "on" for ctx-init --on).
ctx_ancestors() {
  python3 - "$CTX_BIN" "$CTX_WS_ROOT" "$@" <<'PY'
import os, sys, unicodedata

bin_dir, ws_root, mode, start_dir, cur_dir = sys.argv[1:6]
sys.path.insert(0, bin_dir)
import _ctx_links  # noqa: E402
import _ctx_strategy  # noqa: E402
ws_root_real = os.path.realpath(ws_root)
home = os.path.realpath(os.path.expanduser("~"))
cur_real = os.path.realpath(cur_dir)
links = _ctx_links.load_links_quiet()


def short(p):
    if p == home:
        return "~"
    if p.startswith(home + os.sep):
        return "~/" + p[len(home) + 1:]
    return p


def offset(anc):
    return "./" + os.path.relpath(cur_real, anc)


def read_topics(ws_dir):
    out = []
    for name in sorted(os.listdir(ws_dir)):
        h = os.path.join(ws_dir, name, "HANDOFF.md")
        if not os.path.isfile(h):
            continue
        with open(h, encoding="utf-8-sig", errors="replace") as f:
            lines = f.read().splitlines()
        if not lines or lines[0].strip() != "---":
            continue
        topic, updated = "", ""
        for line in lines[1:]:
            if line.strip() == "---":
                break
            if line.startswith("topic:"):
                topic = _ctx_strategy._scalar(line[len("topic:"):])
            elif line.startswith("updated:"):
                updated = _ctx_strategy._scalar(line[len("updated:"):])
        if topic:
            out.append((name, updated))
    # Stable sort keeps alphabetical order when updated dates match.
    return sorted(out, key=lambda t: t[1], reverse=True)


found = []
p = os.path.realpath(start_dir)
while True:
    parent = os.path.dirname(p)
    if parent == p:
        break
    p = parent
    p_nfc = unicodedata.normalize("NFC", p)
    entry = links.get(p_nfc)
    if not entry or not _ctx_links.is_live(p_nfc, entry) or not os.path.isdir(entry["target"]):
        continue
    target = os.path.realpath(entry["target"])
    if entry["mode"] == "worktree" and os.path.isfile(os.path.join(target, "HANDOFF.md")):
        kind = "worktree"
    elif entry["mode"] == "dir" and (os.path.isfile(os.path.join(target, "workspace.json")) or os.path.dirname(target) == ws_root_real):
        kind = "dir mode"
    else:
        continue
    if mode == "on" and kind != "dir mode":
        continue
    found.append((p, kind, target))

if not found:
    sys.exit(1)

nearest = found[0][0]
cur_label = "%s (%s)" % (offset(nearest), short(cur_real))
if mode == "warn":
    print("ctx-start: warning (ancestor context exists, not attached)")
    print("Current directory: " + cur_label)
    print("Ancestor context(s) found (this session is NOT attached):")
    for anc, kind, _ in found:
        print("  - %s (%s, offset %s)" % (short(anc), kind, offset(anc)))
    print("Not attaching automatically. Restart in an ancestor directory to use its context, or run /z-ctx-on here to create a separate workspace.")
elif mode == "on":
    ws, bin_arg, topic, main_branch = sys.argv[6:10]
    cmd = "%s/ctx-init --on --topic %s --nested" % (bin_arg, topic)
    if main_branch:
        cmd += " --main-branch " + main_branch
    anc_paths = ", ".join(short(anc) for anc, _, _ in found)
    noun = "the ancestor directory" if len(found) == 1 else "that ancestor directory"
    print("ctx-init: confirm nested workspace (%s, ancestor dir-mode context exists)" % ws)
    print("Current directory: " + cur_label)
    print("Ancestor dir-mode context(s) found (nothing was written):")
    for anc, _, target in found:
        print("  %s (current dir is %s):" % (short(anc), offset(anc)))
        topics = read_topics(target)
        if topics:
            width = max(len(t[0]) for t in topics)
            for tname, updated in topics:
                print("    - %s  (updated %s)" % (tname.ljust(width), updated or "?"))
        else:
            print("    - (no active topics)")
    print("Next: ask the user to choose one of the three options below.")
    print("  1. (Recommended) Create a new workspace and topic here (%s): run %s" % (short(cur_real), cmd))
    print("  2. Use an ancestor directory's workspace: run nothing, tell the user to restart the agent in %s (%s), and cancel." % (noun, anc_paths))
    print("  3. Cancel: run nothing.")
else:
    sys.exit(2)
PY
}

# Populate CTX_ROOT, CTX_GIT, CTX_WS, and CTX_WS_DIR for a non-worktree directory.
ctx_resolve_dir() {
  CTX_ROOT="$(ctx_dir_root)" || exit 1
  if git -C "$CTX_ROOT" rev-parse --path-format=absolute --git-dir >/dev/null 2>&1; then
    CTX_GIT=1
    CTX_WS="$(ctx_workspace_name "$CTX_ROOT")" || exit 1
  else
    CTX_GIT=""
    CTX_WS="$(ctx_path_workspace "$CTX_ROOT")" || exit 1
    CTX_WS="$(ctx_ws_real "$CTX_WS")"
  fi
  CTX_WS_DIR="$CTX_WS_ROOT/$CTX_WS"
}

# Match ASCII identifiers in C locale so UTF-8 locales cannot accept non-ASCII letters.
ctx_is_ascii_id() {
  local LC_ALL=C
  case "$1" in
    [A-Za-z0-9]*)
      case "$1" in
        *[!A-Za-z0-9._-]*) return 1 ;;
        *) return 0 ;;
      esac ;;
    *) return 1 ;;
  esac
}

# Restrict topic names to ASCII to avoid macOS NFD normalization mismatches.
ctx_check_topic() {
  ctx_is_ascii_id "$1" \
    || die "topic name must use ASCII letters, digits, ._- and start with a letter or digit: $1"
}

# Extract --topic <topic> into CTX_TOPIC_ARG and store remaining args in CTX_ARGS.
# Restore with set -- ${CTX_ARGS[@]+"${CTX_ARGS[@]}"} because bash 3.2 treats empty arrays as unbound.
ctx_take_topic() {
  CTX_TOPIC_ARG=""
  CTX_ARGS=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --topic)
        [ $# -ge 2 ] && [ -n "$2" ] || die "--topic requires a topic name."
        CTX_TOPIC_ARG="$2"
        shift 2 ;;
      *) CTX_ARGS+=("$1"); shift ;;
    esac
  done
}

ctx_session_id() {
  local a="${ANTIGRAVITY_CONVERSATION_ID-}" c="${CODEX_THREAD_ID-}" k="${CLAUDE_CODE_SESSION_ID-}" v="" x
  # Nested tools inherit the outer tool's variable, making session ownership ambiguous if values differ.
  for x in "$a" "$c" "$k"; do
    [ -n "$x" ] || continue
    [ -z "$v" ] || [ "$x" = "$v" ] \
      || die "conflicting session ID environment variables (ANTIGRAVITY_CONVERSATION_ID=$a, CODEX_THREAD_ID=$c, CLAUDE_CODE_SESSION_ID=$k).
  Unset variables that do not belong to this tool and retry."
    v="$x"
  done
  printf '%s\n' "$v"
}

# Marks a dir-mode session that chose no topic. Local state, never committed.
ctx_no_topic_file() {
  printf '%s/.local/state/z-agent/no-topic/%s\n' "$HOME" "$1"
}

# Query dir-mode topics (subdirectories whose HANDOFF frontmatter defines topic).
# Modes are list, find, pick, and table.
ctx_topic() {
  python3 - "$CTX_BIN" "$@" <<'PY'
import os, sys
bin_dir, mode, ws_dir = sys.argv[1:4]
sys.path.insert(0, bin_dir)
import _ctx_handoff  # noqa: E402
import _ctx_strategy  # noqa: E402


def front(path):
    with open(path, encoding="utf-8-sig", errors="replace") as f:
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


first_sentence = _ctx_handoff.first_sentence


topics = []
for name in sorted(os.listdir(ws_dir)) if os.path.isdir(ws_dir) else []:
    h = os.path.join(ws_dir, name, "HANDOFF.md")
    if os.path.isfile(h):
        topic, sessions, updated, body = front(h)
        if topic:
            topics.append((name, sessions, updated, body))
names = [t[0] for t in topics]
if mode == "list":
    sys.stdout.write("".join(n + "\n" for n in names))
    sys.exit(0)
if mode == "table":
    sid = sys.argv[4]
    # Stable sort preserves alphabetical order on ties.
    for name, sessions, updated, body in sorted(topics, key=lambda t: t[2], reverse=True):
        print("\t".join([name, updated or "?", "1" if sid and sid in sessions else "0", first_sentence(body)]))
    sys.exit(0)

want, sid = sys.argv[4:6]
listing = "\n  topics: " + (", ".join(names) or "(none)")
if want and want not in names:
    if os.path.isfile(os.path.join(ws_dir, want, "HANDOFF.md")):
        sys.exit("ctx: %s is a worktree context, not a topic: %s" % (want, os.path.join(ws_dir, want)))
    sys.exit("ctx: topic %s does not exist: %s%s" % (want, os.path.join(ws_dir, want), listing))
bound = [t[0] for t in topics if sid and sid in t[1]]
if mode == "pick":
    # Report a single different binding so ctx-start can confirm before moving the ID.
    if want and len(bound) == 1 and bound[0] != want:
        print("%s\t%s" % (want, bound[0]))
        sys.exit(0)
    if not want and len(bound) == 1:
        want = bound[0]
    print(want)
    sys.exit(0)
if len(bound) > 1:
    sys.exit("ctx: session ID %s is bound to multiple topics: %s. Ask the user which topic to use." % (sid, ", ".join(bound)))
if want and bound and bound[0] != want:
    sys.exit("ctx: session ID %s is bound to topic %s, but --topic %s was passed. Confirm with the user which one is right."
             % (sid, bound[0], want))
if want or bound or len(names) == 1:
    print(want or (bound or names)[0])
    sys.exit(0)
why = "session ID %s is not bound to any topic" % sid if sid else "no session ID"
sys.exit("ctx: cannot determine topic (%s, %d topics). Pass --topic or ask the user.%s"
         % (why, len(names), listing))
PY
}

# Resolve an enabled dir-mode directory only when its local binding points to its own workspace.
ctx_resolve_dir_on() {
  local root target="${1-}"
  [ -z "${CTX_GIT_DUBIOUS-}" ] || die "git refused repository due to dubious ownership: $PWD
$CTX_GIT_DUBIOUS"
  root="$(ctx_dir_root)" || exit 1
  [ -n "$target" ] || target="$(ctx_link_get "$root" dir)"
  [ -n "$target" ] || die "not a linked worktree: $PWD
  agent-context is only used in git worktrees and user-enabled directories."
  ctx_resolve_dir
  # Stop on mismatched bindings so context never redirects silently.
  [ -d "$CTX_WS_DIR" ] && [ -d "$target" ] \
    && [ "$(cd "$target" 2>/dev/null && pwd -P)" = "$(cd "$CTX_WS_DIR" && pwd -P)" ] \
    || die "$CTX_ROOT dir-mode binding does not point to this directory's workspace.
  binding $target, workspace $CTX_WS_DIR. Notify the user."
  CTX_CHECKOUT=""
  [ -z "$CTX_GIT" ] || CTX_CHECKOUT="$CTX_ROOT"
}

# Resolve the active context (worktree or dir mode) and set CTX_MODE, CTX_TOPIC, and CTX_CHECKOUT.
ctx_resolve_ctx() {
  local sid
  if ctx_is_linked_worktree; then
    [ -z "${1-}" ] || die "worktrees do not use topics (--topic $1): $PWD"
    ctx_resolve
    CTX_MODE=worktree CTX_TOPIC="" CTX_CHECKOUT="$CTX_WORKTREE"
    return 0
  fi
  ctx_resolve_dir_on
  [ -z "${1-}" ] || ctx_check_topic "$1"
  sid="$(ctx_session_id)" || exit 1
  [ -z "$sid" ] || [ ! -e "$(ctx_no_topic_file "$sid")" ] \
    || die "session $sid chose to proceed without a topic, so agent-context is off for this session.
  To attach it, run ctx-start --session $sid --topic <topic>."
  CTX_TOPIC="$(ctx_topic find "$CTX_WS_DIR" "${1-}" "$sid")" || exit 1
  CTX_MODE=dir
  # Reuse CTX_BRANCH_DIR for the topic so commit scopes and messages share one code path.
  CTX_BRANCH_DIR="$CTX_TOPIC"
  CTX_DIR="$CTX_WS_DIR/$CTX_TOPIC"
}

# Resolve workspace for linked worktrees, dir mode, or git checkouts with an existing workspace.
ctx_resolve_ws() {
  local root target
  if [ -n "${1-}" ] || ctx_is_linked_worktree; then
    ctx_resolve_ctx "${1-}"
    return 0
  fi
  [ -z "${CTX_GIT_DUBIOUS-}" ] || die "git refused repository due to dubious ownership: $PWD
$CTX_GIT_DUBIOUS"
  root="$(ctx_dir_root)" || exit 1
  target="$(ctx_link_get "$root" dir)"
  if [ -n "$target" ]; then
    ctx_resolve_dir_on "$target"
    CTX_MODE=dir CTX_TOPIC=""
    return 0
  fi
  if git -C "$root" rev-parse --path-format=absolute --git-dir >/dev/null 2>&1; then
    CTX_ROOT="$root"
    CTX_GIT=1
    CTX_WS="$(ctx_workspace_name "$CTX_ROOT")" || exit 1
    CTX_WS_DIR="$CTX_WS_ROOT/$CTX_WS"
    if [ -f "$CTX_WS_DIR/workspace.json" ]; then
      CTX_MODE=dir CTX_TOPIC="" CTX_CHECKOUT="$CTX_ROOT"
      return 0
    fi
    die "no workspace found for repository: $CTX_ROOT
  Create one from a linked worktree or enable dir mode with /z-ctx-on."
  fi
  die "not a linked worktree: $PWD
  agent-context is only used in git worktrees and user-enabled directories."
}
