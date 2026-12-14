#!/usr/bin/env bash
# Test ctx-status promotion trigger counts.
#
# Usage  tests/test_status.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
export HOME=$S
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

mkdir -p "$Z_AGENT_CONTEXT"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed

git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init
WT="$S/wt/wt-a"
git -C "$S/repo" worktree add -q -b wt-a "$WT" main
(cd "$WT" && "$BIN/ctx-init" >/dev/null 2>&1)
H="$Z_AGENT_CONTEXT/workspaces/repo/wt-a/HANDOFF.md"
cp "$H" "$S/handoff.orig"

check_sessions() {
  python3 - "$S/handoff.orig" "$H" "$3" <<'PY'
import sys
src, dst, repl = sys.argv[1:4]
with open(src) as f:
    s = f.read()
with open(dst, "w") as f:
    f.write(s.replace("sessions: []\n", repl + "\n", 1))
PY
  local out got
  out=$(cd "$WT" && "$BIN/ctx-status" 2>&1)
  got=$(sed -n 's/^\[\(.\)\] sessions >= 3 *: \([0-9]*\)$/\1\2/p' <<<"$out")
  if [ "$got" = "$1" ]; then ok "sessions $2"; else bad "sessions $2 expected=[$1] got=[$got]"; fi
}
check_sessions ' 0' 'empty inline'     'sessions: []'
check_sessions ' 1' 'single value'     'sessions: a'
check_sessions 'x3' 'inline 3'         'sessions: [a, b, c]'
check_sessions 'x3' 'block 3'          $'sessions:\n  - a\n  - b\n  - c'
check_sessions ' 2' 'unindented block' $'sessions:\n- a\n- b'
check_sessions 'x4' 'block with header comment' $'sessions: # managed by ctx-session\n  - a\n  - b\n  - c\n  - d'
check_sessions ' 2' 'inline with comment' 'sessions: [a, b] # one, two'
check_sessions ' 0' 'empty inline with comment' 'sessions: [] # none'
check_sessions ' 2' 'block with item comments' $'sessions: # note\n  # standalone\n  - a # first\n  - # empty\n  - b'

python3 - "$S/handoff.orig" "$H" <<'PY'
import sys
src, dst = sys.argv[1:3]
with open(src) as f:
    s = f.read()
with open(dst, "w") as f:
    f.write(s.replace("sessions: []\n", "sessions: # managed by ctx-session\n  - a\n  - b\n  - c\n  - d\n", 1))
PY
sess_out=$(cd "$WT" && "$BIN/ctx-session" e 2>&1); sess_rc=$?
out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $sess_rc -eq 0 ] && [ $rc -eq 0 ] && grep -qxF '[x] sessions >= 3       : 5' <<<"$out"; then
  ok "ctx-session and ctx-status agree on commented sessions header"
else
  bad "commented sessions agreement sess=$sess_rc/$sess_out rc=$rc $out"
fi
cp "$S/handoff.orig" "$H"

out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 0   (vs main)' <<<"$out"; then
  ok "changed files compares against main"; else bad "changed files rc=$rc $out"; fi
git -C "$S/repo" branch -m main trunk
out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qF '[?] changed files >= 10 : ?   (vs main failed' <<<"$out"; then
  ok "missing main ref reports changed files as ?"; else bad "missing main ref rc=$rc $out"; fi
git -C "$S/repo" branch -m trunk main

# Remote and upstream main comparison
git init -q --bare -b main "$S/rem.git"
git clone -q "$S/rem.git" "$S/rem-repo" 2>/dev/null
git -C "$S/rem-repo" commit -q --allow-empty -m init
git -C "$S/rem-repo" push -q -u origin main

git clone -q "$S/rem.git" "$S/pusher"
i=1
while [ $i -le 12 ]; do
  echo "r$i" > "$S/pusher/r$i.txt"
  i=$((i + 1))
done
git -C "$S/pusher" add -A && git -C "$S/pusher" commit -q -m "remote 12 files"
git -C "$S/pusher" push -q origin main
git -C "$S/rem-repo" fetch -q origin

WT_BEHIND="$S/wt/wt-behind"
git -C "$S/rem-repo" worktree add -q -b wt-behind "$WT_BEHIND" origin/main
echo a > "$WT_BEHIND/f1.txt" && echo b > "$WT_BEHIND/f2.txt"
git -C "$WT_BEHIND" add -A && git -C "$WT_BEHIND" commit -q -m "feat 2 files"
(cd "$WT_BEHIND" && "$BIN/ctx-init" >/dev/null 2>&1)
out=$(cd "$WT_BEHIND" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 2   (vs origin/main)' <<<"$out"; then
  ok "changed files compares against upstream when local main is behind"
else
  bad "changed files behind upstream rc=$rc $out"
fi

git -C "$S/rem-repo" merge -q --ff-only origin/main
out=$(cd "$WT_BEHIND" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 2   (vs main)' <<<"$out"; then
  ok "changed files compares against main when local main matches upstream"
else
  bad "changed files equal upstream rc=$rc $out"
fi

i=1
while [ $i -le 12 ]; do
  echo "l$i" > "$S/rem-repo/l$i.txt"
  i=$((i + 1))
done
git -C "$S/rem-repo" add -A && git -C "$S/rem-repo" commit -q -m "local 12 files"
WT_AHEAD="$S/wt/wt-ahead"
git -C "$S/rem-repo" worktree add -q -b wt-ahead "$WT_AHEAD" main
echo x > "$WT_AHEAD/local-only.txt"
git -C "$WT_AHEAD" add -A && git -C "$WT_AHEAD" commit -q -m "local feat 1 file"
(cd "$WT_AHEAD" && "$BIN/ctx-init" >/dev/null 2>&1)
out=$(cd "$WT_AHEAD" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 1   (vs main)' <<<"$out"; then
  ok "changed files compares against main when local main is ahead of upstream"
else
  bad "changed files ahead of upstream rc=$rc $out"
fi

echo div > "$S/pusher/div.txt"
git -C "$S/pusher" add -A && git -C "$S/pusher" commit -q -m "remote diverged"
git -C "$S/pusher" push -q origin main
git -C "$S/rem-repo" fetch -q origin
WT_DIV="$S/wt/wt-div"
git -C "$S/rem-repo" worktree add -q -b wt-div "$WT_DIV" origin/main
echo d1 > "$WT_DIV/d1.txt" && echo d2 > "$WT_DIV/d2.txt" && echo d3 > "$WT_DIV/d3.txt"
git -C "$WT_DIV" add -A && git -C "$WT_DIV" commit -q -m "div feat 3 files"
(cd "$WT_DIV" && "$BIN/ctx-init" >/dev/null 2>&1)
out=$(cd "$WT_DIV" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 3   (vs origin/main)' <<<"$out"; then
  ok "changed files prefers upstream when local main and upstream diverge"
else
  bad "changed files diverged rc=$rc $out"
fi

git init -q --bare -b main "$S/up.git"
git -C "$S/pusher" push -q "$S/up.git" main
echo u1 > "$S/pusher/u1.txt" && echo u2 > "$S/pusher/u2.txt"
git -C "$S/pusher" add -A && git -C "$S/pusher" commit -q -m "upstream ahead"
git -C "$S/pusher" push -q "$S/up.git" main
git -C "$S/rem-repo" remote add upstream "$S/up.git"
git -C "$S/rem-repo" fetch -q upstream
git -C "$S/rem-repo" branch --set-upstream-to=upstream/main main >/dev/null
WT_UP="$S/wt/wt-up"
git -C "$S/rem-repo" worktree add -q -b wt-up "$WT_UP" upstream/main
echo uf > "$WT_UP/uf.txt"
git -C "$WT_UP" add -A && git -C "$WT_UP" commit -q -m "upstream feat 1 file"
(cd "$WT_UP" && "$BIN/ctx-init" >/dev/null 2>&1)
out=$(cd "$WT_UP" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 1   (vs upstream/main)' <<<"$out"; then
  ok "changed files uses configured non-origin upstream over origin/main"
else
  bad "changed files non-origin upstream rc=$rc $out"
fi

git -C "$S/rem-repo" branch --unset-upstream main
git -C "$S/rem-repo" reset -q --hard origin/main~1
out=$(cd "$WT_DIV" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 3   (vs origin/main)' <<<"$out"; then
  ok "changed files falls back to origin/main when no upstream is configured and origin is ahead"
else
  bad "changed files no-upstream origin ahead rc=$rc $out"
fi
git -C "$S/rem-repo" reset -q --hard origin/main
echo loc2 > "$S/rem-repo/loc2.txt"
git -C "$S/rem-repo" add -A && git -C "$S/rem-repo" commit -q -m "local ahead no upstream"
WT_LOC_NOUP="$S/wt/wt-loc-noup"
git -C "$S/rem-repo" worktree add -q -b wt-loc-noup "$WT_LOC_NOUP" main
echo ln > "$WT_LOC_NOUP/ln.txt"
git -C "$WT_LOC_NOUP" add -A && git -C "$WT_LOC_NOUP" commit -q -m "local noup 1 file"
(cd "$WT_LOC_NOUP" && "$BIN/ctx-init" >/dev/null 2>&1)
out=$(cd "$WT_LOC_NOUP" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 1   (vs main)' <<<"$out"; then
  ok "changed files keeps local main when no upstream is configured and local main is ahead"
else
  bad "changed files no-upstream local ahead rc=$rc $out"
fi

git -C "$S/rem-repo" branch -m main moved-main
out=$(cd "$WT_DIV" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 3   (vs origin/main)' <<<"$out"; then
  ok "changed files uses origin/main when local main ref is missing"
else
  bad "changed files missing local main with origin rc=$rc $out"
fi
git -C "$S/rem-repo" branch -m moved-main main

git -C "$S/rem-repo" branch --set-upstream-to=upstream/main main >/dev/null
git -C "$S/rem-repo" update-ref -d refs/remotes/upstream/main
git -C "$S/rem-repo" update-ref -d refs/remotes/origin/main
out=$(cd "$WT_LOC_NOUP" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 1   (vs main)' <<<"$out"; then
  ok "changed files falls back to local main when upstream ref is gone"
else
  bad "changed files gone upstream rc=$rc $out"
fi

EMPTY_TREE=$(git -C "$S/rem-repo" hash-object -t tree /dev/null)
ORPHAN_SHA=$(git -C "$S/rem-repo" commit-tree "$EMPTY_TREE" -m "orphan root")
git -C "$S/rem-repo" update-ref refs/remotes/origin/main "$ORPHAN_SHA"
git -C "$S/rem-repo" branch --set-upstream-to=origin/main main >/dev/null
out=$(cd "$WT_LOC_NOUP" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 1   (vs main)' <<<"$out"; then
  ok "changed files falls back to local main when upstream has no common ancestor with HEAD"
else
  bad "changed files unrelated upstream fallback rc=$rc $out"
fi

WT_MERGED="$S/wt/wt-merged"
WT_ZERO="$S/wt/wt-zero"
git -C "$S/repo" worktree add -q -b wt-merged "$WT_MERGED" main
git -C "$S/repo" worktree add -q -b wt-zero "$WT_ZERO" main
(cd "$WT_MERGED" && "$BIN/ctx-init" >/dev/null 2>&1)
(cd "$WT_ZERO" && "$BIN/ctx-init" >/dev/null 2>&1)
git -C "$WT_MERGED" commit -q --allow-empty -m m1
git -C "$S/repo" merge -q --no-ff wt-merged -m "merge wt-merged"
out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '  wt-merged (branch: wt-merged)' <<<"$out" \
   && ! grep -qF 'wt-zero (branch:' <<<"$out" \
   && ! grep -q '^--- Stale candidates' <<<"$out"; then
  ok "cleanup candidates report --no-ff merged branch and filter zero-commit branch"
else
  bad "cleanup candidates rc=$rc $out"
fi

git -C "$S/repo" branch -m main trunk
out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
cleanup_sec=$(awk '/^--- Cleanup candidates/{flag=1} /^$/{if(flag) exit} flag' <<<"$out")
if [ $rc -eq 0 ] && grep -qF '  ? (' <<<"$cleanup_sec" && grep -qF 'failed' <<<"$cleanup_sec" \
   && ! grep -qxF '  (none)' <<<"$cleanup_sec"; then
  ok "missing main ref reports cleanup candidates as ? failed instead of (none)"
else
  bad "missing main ref cleanup rc=$rc cleanup=[$cleanup_sec]"
fi
git -C "$S/repo" branch -m trunk main

# Stale candidates
HOST=$(hostname)
WT_STALE="$S/wt/wt-stale"
WT_BONLY="$S/wt/wt-branch-only"
WT_DET="$S/wt/wt-detached"
WT_MOVED="$S/wt/wt-moved"
WT_LEFTOVER="$S/wt/wt-leftover"
WT_PRUNABLE="$S/wt/wt-prunable"
WT_REUSED="$S/wt/wt-reused"
for pair in "wt-stale:$WT_STALE" "wt-branch-only:$WT_BONLY" "wt-detached:$WT_DET" \
            "wt-moved:$WT_MOVED" "wt-leftover:$WT_LEFTOVER" "wt-prunable:$WT_PRUNABLE" "wt-reused:$WT_REUSED"; do
  b=${pair%%:*} d=${pair#*:}
  git -C "$S/repo" worktree add -q -b "$b" "$d" main
  (cd "$d" && "$BIN/ctx-init" >/dev/null 2>&1)
done
git -C "$S/repo" worktree remove "$WT_STALE"
git -C "$S/repo" branch -D wt-stale >/dev/null
git -C "$S/repo" worktree remove "$WT_BONLY"
git -C "$WT_DET" checkout -q --detach
git -C "$S/repo" branch -D wt-detached >/dev/null
git -C "$S/repo" worktree move "$WT_MOVED" "$S/wt/wt-moved-elsewhere"
git -C "$S/wt/wt-moved-elsewhere" checkout -q --detach
git -C "$S/repo" branch -D wt-moved >/dev/null
rm -f "$WT_LEFTOVER/.git"
git -C "$S/repo" worktree prune
git -C "$S/repo" branch -D wt-leftover >/dev/null
echo artifact > "$WT_LEFTOVER/keep.txt"
rm -rf "$WT_PRUNABLE"
git -C "$S/repo" update-ref -d refs/heads/wt-prunable
git -C "$S/repo" worktree remove "$WT_REUSED"
git -C "$S/repo" branch -D wt-reused >/dev/null
git -C "$S/repo" worktree add -q -b wt-reused-new "$WT_REUSED" main
(cd "$WT_REUSED" && "$BIN/ctx-init" --existing keep >/dev/null 2>&1)
(cd "$S/repo" && "$BIN/ctx-init" --on --topic side-note >/dev/null 2>&1)
WS_CTX="$Z_AGENT_CONTEXT/workspaces/repo"
mkdir -p "$WS_CTX/wt-other-host" "$WS_CTX/wt-both-hosts" "$WS_CTX/wt-no-wt" "$WS_CTX/wt-inactive"
printf -- '---\nworkspace: repo\nbranch_dir: wt-other-host\nbranch: feat/remote\nmetrics: []\ntier: lite\nstatus: active\nupdated: 2026-01-01\nsessions: []\nworktrees:\n  - other-box.example: ~/wt/wt-other-host\n---\n' > "$WS_CTX/wt-other-host/HANDOFF.md"
printf -- '---\nworkspace: repo\nbranch_dir: wt-both-hosts\nbranch: feat/both\nmetrics: []\ntier: lite\nstatus: active\nupdated: 2026-01-01\nsessions: []\nworktrees:\n  - %s: ~/wt/wt-both-hosts\n  - other-box.example: ~/wt/wt-both-hosts\n---\n' "$HOST" > "$WS_CTX/wt-both-hosts/HANDOFF.md"
printf -- '---\nworkspace: repo\nbranch_dir: wt-no-wt\nbranch: \nmetrics: []\ntier: lite\nstatus: active\nupdated: 2026-01-01\nsessions: []\nworktrees: []\n---\n' > "$WS_CTX/wt-no-wt/HANDOFF.md"
printf -- '---\nworkspace: repo\nbranch_dir: wt-inactive\nbranch: feat/inactive\nmetrics: []\ntier: lite\nstatus: abandoned\nupdated: 2026-01-01\nsessions: []\nworktrees:\n  - %s: ~/wt/wt-inactive\n---\n' "$HOST" > "$WS_CTX/wt-inactive/HANDOFF.md"

out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
stale_sec=$(awk '/^--- Stale candidates/{flag=1} /^--- /{if(!/^--- Stale candidates/) flag=0} flag' <<<"$out")
if [ $rc -eq 0 ] \
   && grep -qxF -- '--- Stale candidates (branch and worktree missing) ---' <<<"$stale_sec" \
   && grep -qxF '  wt-stale (branch: wt-stale)' <<<"$stale_sec" \
   && grep -qxF '  wt-leftover (branch: wt-leftover)' <<<"$stale_sec" \
   && grep -qxF '  wt-prunable (branch: wt-prunable)' <<<"$stale_sec" \
   && grep -qxF '  wt-reused (branch: wt-reused)' <<<"$stale_sec" \
   && grep -qxF '  wt-no-wt (no branch)' <<<"$stale_sec" \
   && grep -qxF '  wt-both-hosts (branch: feat/both; other host: other-box.example)' <<<"$stale_sec"; then
  ok "stale candidates flag orphaned, leftover, prunable, reused-path, hostless, and dual-host contexts"
else
  bad "stale candidates positive rc=$rc stale=[$stale_sec]"
fi
if [ $rc -eq 0 ] \
   && grep -qxF '  wt-stale (branch: wt-stale)' <<<"$stale_sec" \
   && ! grep -qF 'wt-branch-only' <<<"$stale_sec" \
   && ! grep -qF 'wt-detached' <<<"$stale_sec" \
   && ! grep -qF 'wt-moved' <<<"$stale_sec" \
   && ! grep -qF 'wt-reused-2' <<<"$stale_sec" \
   && ! grep -qF 'side-note' <<<"$stale_sec" \
   && ! grep -qF 'wt-other-host' <<<"$stale_sec" \
   && ! grep -qF 'wt-inactive' <<<"$stale_sec" \
   && ! grep -qF '  wt-a (' <<<"$stale_sec"; then
  ok "stale candidates skip live branch, live detached or moved worktree, topics, other-host-only, and non-active contexts"
else
  bad "stale candidates negative rc=$rc stale=[$stale_sec]"
fi

# Unbound live worktree stays non-stale through its worktrees entry.
python3 "$BIN/_ctx_links.py" remove "$WT_DET" worktree >/dev/null
out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
stale_sec=$(awk '/^--- Stale candidates/{flag=1} /^--- /{if(!/^--- Stale candidates/) flag=0} flag' <<<"$out")
if [ $rc -eq 0 ] && grep -qxF '  wt-stale (branch: wt-stale)' <<<"$stale_sec" \
   && ! grep -qF 'wt-detached' <<<"$stale_sec"; then
  ok "stale candidates keep unlinked live worktree matched by worktrees path"
else
  bad "unlinked live worktree rc=$rc stale=[$stale_sec]"
fi

out=$(cd "$S/repo" && "$BIN/ctx-status" --topic side-note 2>&1); rc=$?
if [ $rc -eq 0 ] && ! grep -q '^--- Stale candidates' <<<"$out"; then
  ok "dir-mode ctx-status skips stale candidates"
else
  bad "dir-mode stale skip rc=$rc $out"
fi

good=1
python3 - "$BIN" "$S" "$WT" <<'PY' || good=0
import contextlib, io, os, sys
bin_dir, s, wt = sys.argv[1:4]
sys.path.insert(0, bin_dir)
import _ctx_core, _ctx_links
paths = _ctx_core.load_paths(quiet_overrides=True)

fm1 = os.path.join(s, "fm1.md")
fm2 = os.path.join(s, "fm2.md")
with open(fm1, "wb") as f:
    f.write(b"---\r\nfoo:   bar  \r\nempty:   \n---\nbody\n")
with open(fm2, "wb") as f:
    f.write(b"no frontmatter\nfoo: nope\n")
assert _ctx_core.fm_get(fm1, "foo") == "bar"
assert _ctx_core.fm_get(fm1, "empty") == ""
assert _ctx_core.fm_get(fm1, "missing") == ""
assert _ctx_core.fm_get(fm2, "foo") == ""

fmcmt = os.path.join(s, "fmcmt.md")
with open(fmcmt, "wb") as f:
    f.write((
        "---\r\ntier: full # promoted\r\nbranch: feat/fix#123 # issue\r\ntopic: # empty\r\n"
        "tab: val\t# tab note\r\nquoted: \"a # b\" # dquote\r\nsingle: 'c # d' # squote\r\n"
        "worktrees:\r\n# standalone comment inside worktrees\r\n  - box1: %s # primary\r\n---\r\n" % wt
    ).encode("utf-8"))
assert _ctx_core.fm_get(fmcmt, "tier") == "full"
assert _ctx_core.fm_get(fmcmt, "branch") == "feat/fix#123"
assert _ctx_core.fm_get(fmcmt, "topic") == ""
assert _ctx_core.fm_get(fmcmt, "tab") == "val"
assert _ctx_core.fm_get(fmcmt, "quoted") == "a # b"
assert _ctx_core.fm_get(fmcmt, "single") == "c # d"
m = _ctx_core.match_handoff(fmcmt, wt, wt, "box1", "feat/fix#123")
assert m == (True, True), m

tdir = os.path.join(s, "tdir")
os.makedirs(os.path.join(tdir, "wt-blank"), exist_ok=True)
os.makedirs(os.path.join(tdir, "top-cmt"), exist_ok=True)
os.makedirs(os.path.join(s, "anc", "sub"), exist_ok=True)
with open(os.path.join(tdir, "wt-blank", "HANDOFF.md"), "w", encoding="utf-8") as f:
    f.write("---\ntopic: # empty\nupdated: 2026-01-01 # note\n---\n")
with open(os.path.join(tdir, "top-cmt", "HANDOFF.md"), "w", encoding="utf-8") as f:
    f.write("---\ntopic: top-cmt # active\nupdated: 2026-01-02 # stamp\nsessions: []\n---\n## Current Status\nOk.\n")
assert _ctx_core.topic_list(tdir) == ["top-cmt"]
tbl = _ctx_core.topic_table(tdir, "")
assert len(tbl) == 1 and tbl[0][0] == "top-cmt" and tbl[0][1] == "2026-01-02"
with open(os.path.join(tdir, "workspace.json"), "w", encoding="utf-8") as f:
    f.write('{"path":"%s","main_branch":"main"}\n' % os.path.join(s, "anc"))
_ctx_links.set_binding(os.path.join(s, "anc"), "dir", "tdir", tdir)
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    ok_anc = _ctx_core.find_ancestors(paths, "on", os.path.join(s, "anc", "sub"), os.path.join(s, "anc", "sub"), ws="sub", bin_arg=bin_dir, topic="main")
assert ok_anc and "    - top-cmt  (updated 2026-01-02)" in buf.getvalue() and "wt-blank" not in buf.getvalue()

assert _ctx_core.is_ascii_id("A_1.2-3")
for bad_id in ("", ".dot", "-dash", "a b", "café", "élan"):
    assert not _ctx_core.is_ascii_id(bad_id), bad_id

fmbom = os.path.join(s, "fmbom.md")
with open(fmbom, "wb") as f:
    f.write(b"\xef\xbb\xbf---\r\nbranch: feat/bom\r\nupdated: 2026-01-01\r\nworktrees:\r\n  - box1: " + wt.encode("utf-8") + b"\r\n---\r\nbody caf\xe9\r\n")
assert _ctx_core.fm_get(fmbom, "branch") == "feat/bom"
assert _ctx_core.fm_get(fmbom, "updated") == "2026-01-01"
assert _ctx_core.match_handoff(fmbom, wt, wt, "box1", "feat/bom") == (True, True)
_ctx_core.fm_set(fmbom, "updated", "2026-02-02", paths.data)
assert _ctx_core.fm_get(fmbom, "updated") == "2026-02-02"
raw = open(fmbom, "rb").read()
assert raw.startswith(b"\xef\xbb\xbf---\r\n"), raw[:20]
assert b"updated: 2026-02-02\r\n" in raw, raw
assert b"body caf\xe9\r\n" in raw, raw
PY
if [ $good -eq 1 ]; then ok "fm_get, fm_set, match_handoff, and is_ascii_id handle BOM and edge cases"; else bad "helper edge cases"; fi

WT_BOM="$S/wt/wt-bom"
git -C "$S/repo" worktree add -q -b wt-bom "$WT_BOM" main
(cd "$WT_BOM" && "$BIN/ctx-start" --session bom-0 >/dev/null 2>&1)
HBOM="$Z_AGENT_CONTEXT/workspaces/repo/wt-bom/HANDOFF.md"
python3 - "$HBOM" <<'PY'
import sys
p = sys.argv[1]
raw = open(p, "rb").read()
open(p, "wb").write(b"\xef\xbb\xbf" + raw + b"\ncaf\xe9\n")
PY
WJ="$Z_AGENT_CONTEXT/workspaces/repo/workspace.json"
cp "$WJ" "$S/wj.orig"
python3 - "$WJ" <<'PY'
import sys
p = sys.argv[1]
raw = open(p, "rb").read()
open(p, "wb").write(b"\xef\xbb\xbf" + raw)
PY
st_out=$(cd "$WT_BOM" && "$BIN/ctx-status" 2>&1); st_rc=$?
se_out=$(cd "$WT_BOM" && "$BIN/ctx-session" bom-1 2>&1); se_rc=$?
go_out=$(cd "$WT_BOM" && "$BIN/ctx-start" --session bom-2 2>&1); go_rc=$?
hk_out=$(printf '{"conversationId":"bom-3","workspacePaths":["%s"]}' "$WT_BOM" | "$BIN/ctx-hook" antigravity 2>&1); hk_rc=$?
bom_ok=1
python3 - "$HBOM" <<'PY' || bom_ok=0
import sys
raw = open(sys.argv[1], "rb").read()
assert raw.startswith(b"\xef\xbb\xbf---\n"), raw[:20]
assert b"caf\xe9\n" in raw, raw[-20:]
PY
if [ $st_rc -eq 0 ] && grep -qx 'tier      : lite' <<<"$st_out" && grep -qx 'status    : active' <<<"$st_out" \
   && [ $se_rc -eq 0 ] && grep -qx 'ctx-session: bom-1 added' <<<"$se_out" \
   && [ $go_rc -eq 0 ] && grep -qx 'ctx-session: bom-2 added' <<<"$go_out" \
   && [ $hk_rc -eq 0 ] && grep -qF '[z-agent hook]' <<<"$hk_out" && grep -qF 'sessions >= 3       : 4' <<<"$hk_out" \
   && [ $bom_ok -eq 1 ]; then
  ok "UTF-8 BOM in HANDOFF.md and workspace.json works through status, session, start, and hook"
else
  bad "BOM e2e st=$st_rc se=$se_rc go=$go_rc hk=$hk_rc bom=$bom_ok se=[$se_out] hk=[$hk_out]"
fi
cp "$S/wj.orig" "$WJ"

# Full-tier directory guide lists every template directory, and only in full tier.
cp "$H" "$S/handoff.tier"
lite_out=$(cd "$WT" && "$BIN/ctx-status" 2>&1)
sed -i.bak 's/^tier: lite$/tier: full/' "$H"
full_out=$(cd "$WT" && "$BIN/ctx-status" 2>&1)
guide=$(sed -n '/^--- Full-tier directories/,/^$/p' <<<"$full_out")
missing=""
for d in "$BIN/../_template_branch_full"/*/; do
  n=$(basename "$d")
  grep -q "^$n/ " <<<"$guide" || missing="$missing $n"
done
if [ -n "$guide" ] && [ -z "$missing" ] && grep -qx 'tier      : full' <<<"$full_out" \
   && grep -qx 'tier      : lite' <<<"$lite_out" && ! grep -q 'Full-tier directories' <<<"$lite_out"; then
  ok "full tier prints a guide for every full-tier directory and lite tier does not"
else
  bad "full-tier guide missing=[$missing] guide=[$guide]"
fi
cp "$S/handoff.tier" "$H"; rm -f "$H.bak"

# Trailing # comments in HANDOFF frontmatter values do not break ctx-status.
mkdir -p "$S/strat/okr"
printf -- '---\nas_of: 2026-01-01\nreview_by: 2099-01-01\nactive_layers: [okr]\nokr_file: okr/q.md\n---\n## Focus This Quarter\n- KR1001 test\n' > "$S/strat/STRATEGY.md"
printf -- '# OKR\n- KR1001 test\n' > "$S/strat/okr/q.md"
cp "$H" "$S/handoff.cmt"
python3 - "$H" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
s = re.sub(r"^tier: .*$", "tier: full # promoted", s, count=1, flags=re.M)
s = re.sub(r"^status: .*$", "status: active # wip", s, count=1, flags=re.M)
s = re.sub(r"^metrics: .*$", 'metrics: ["KR1001"] # q4 goal', s, count=1, flags=re.M)
s = re.sub(r"^branch: .*$", "branch: feat/fix#42 # issue ref", s, count=1, flags=re.M)
s = re.sub(r"^updated: .*$", "updated: 2026-01-02 # stamp", s, count=1, flags=re.M)
open(sys.argv[1], "w").write(s)
PY
cp "$WS_CTX/wt-detached/HANDOFF.md" "$S/wt-det.orig"
printf -- '---\nworkspace: repo\nbranch_dir: wt-detached\nbranch: wt-detached # detached\nmetrics: [] # none\ntier: lite # stay\nstatus: active # live\nupdated: 2026-01-02 # stamp\nsessions: []\nworktrees:\n  - %s: %s # primary\n---\n' "$HOST" "$WT_DET" > "$WS_CTX/wt-detached/HANDOFF.md"
cmt_full=$(cd "$WT" && Z_AGENT_STRATEGY="$S/strat" "$BIN/ctx-status" 2>&1); cmt_rc=$?
printf -- '---\nworkspace: repo\nbranch_dir: wt-detached\nbranch: wt-detached\nmetrics: []\ntier: lite\nstatus: active\nupdated: 2026-01-02\nsessions: []\nworktrees: "%s: %s" # inline\n---\n' "$HOST" "$WT_DET" > "$WS_CTX/wt-detached/HANDOFF.md"
cmt_inline=$(cd "$WT" && Z_AGENT_STRATEGY="$S/strat" "$BIN/ctx-status" 2>&1); cmt_irc=$?
cp "$S/wt-det.orig" "$WS_CTX/wt-detached/HANDOFF.md"
python3 - "$H" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
s = re.sub(r"^tier: .*$", "tier: lite # stay lite", s, count=1, flags=re.M)
open(sys.argv[1], "w").write(s)
PY
cmt_lite=$(cd "$WT" && Z_AGENT_STRATEGY="$S/strat" "$BIN/ctx-status" 2>&1); cmt_lrc=$?
if [ $cmt_rc -eq 0 ] && [ $cmt_irc -eq 0 ] && [ $cmt_lrc -eq 0 ] \
   && grep -qx 'tier      : full' <<<"$cmt_full" \
   && grep -qx 'status    : active' <<<"$cmt_full" \
   && grep -qx 'branch    : feat/fix#42' <<<"$cmt_full" \
   && grep -qF 'Branch metrics: KR1001 · ★ Impact' <<<"$cmt_full" \
   && ! grep -qF 'IDs not found in OKR files' <<<"$cmt_full" \
   && grep -q '^--- Full-tier directories' <<<"$cmt_full" \
   && grep -qF 'updated             : 2026-01-02 (latest history:' <<<"$cmt_full" \
   && grep -qE '^ +\* wt-a +active +full +2026-01-02 +\["KR1001"\]$' <<<"$cmt_full" \
   && ! grep -qF 'wt-detached (' <<<"$cmt_full" \
   && ! grep -qF 'wt-detached (' <<<"$cmt_inline" \
   && grep -qx 'tier      : lite' <<<"$cmt_lite" \
   && grep -qF 'propose ctx-promote to the user' <<<"$cmt_lite" \
   && ! grep -q '^--- Full-tier directories' <<<"$cmt_lite"; then
  ok "ctx-status strips trailing # comments in HANDOFF frontmatter while keeping # inside values"
else
  bad "ctx-status frontmatter comments rc=$cmt_rc/$cmt_irc/$cmt_lrc full=[$cmt_full] inline=[$cmt_inline] lite=[$cmt_lite]"
fi
cp "$S/handoff.cmt" "$H"

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
