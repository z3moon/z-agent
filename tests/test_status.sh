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
   && ! grep -qF 'wt-zero (branch:' <<<"$out"; then
  ok "cleanup candidates report --no-ff merged branch and filter zero-commit branch"
else
  bad "cleanup candidates rc=$rc $out"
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
