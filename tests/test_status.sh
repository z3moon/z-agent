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

out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF '[ ] changed files >= 10 : 0   (vs main)' <<<"$out"; then
  ok "changed files compares against main"; else bad "changed files rc=$rc $out"; fi
git -C "$S/repo" branch -m main trunk
out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qF '[?] changed files >= 10 : ?   (vs main failed' <<<"$out"; then
  ok "missing main ref reports changed files as ?"; else bad "missing main ref rc=$rc $out"; fi
git -C "$S/repo" branch -m trunk main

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

# Unlinked live worktree stays non-stale through its worktrees entry.
rm -f "$WT_DET/.agent-context"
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
(
  source "$BIN/_ctx-lib.sh"
  printf -- '---\r\nfoo:   bar  \r\nempty:   \n---\nbody\n' > "$S/fm1.md"
  printf 'no frontmatter\nfoo: nope\n' > "$S/fm2.md"
  [ "$(ctx_fm_get "$S/fm1.md" foo)" = "bar" ] || exit 1
  [ -z "$(ctx_fm_get "$S/fm1.md" empty)" ] || exit 1
  [ -z "$(ctx_fm_get "$S/fm1.md" missing)" ] || exit 1
  [ -z "$(ctx_fm_get "$S/fm2.md" foo)" ] || exit 1
  ctx_is_ascii_id "A_1.2-3" || exit 1
  for bad_id in "" ".dot" "-dash" "a b" "café" "한글"; do
    ! ctx_is_ascii_id "$bad_id" || exit 1
  done
) || good=0
if [ $good -eq 1 ]; then ok "ctx_fm_get and ctx_is_ascii_id handle edge cases"; else bad "helper edge cases"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
