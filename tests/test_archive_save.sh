#!/usr/bin/env bash
# Test ctx-archive impact gate, detached HEAD branch protection, and ctx-save --archived.
#
# Usage  tests/test_archive_save.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
trap 'rm -rf "$S"' EXIT
DATA=$S/ctx
export Z_AGENT_CONTEXT=$DATA
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init
mkdir -p "$DATA/workspaces/demo"
git init -q -b main "$DATA"
cat > "$DATA/workspaces/demo/workspace.json" <<EOF
{"path": "$S/repo", "main_branch": "main"}
EOF
mkctx() {
  local d=$DATA/workspaces/demo/$1
  mkdir -p "$d/history"
  printf -- '---\nbranch: %s\nstatus: active\nupdated: 2000-01-01\n---\n' "$1" > "$d/HANDOFF.md"
  printf '# day\n' > "$d/history/2026-01-01-x.md"
  git -C "$S/repo" worktree add -q -b "$1" "$S/wt/$1" main
  ln -s "$d" "$S/wt/$1/.agent-context"
}
for b in b1 b2 b3 b4; do mkctx $b; done
git -C "$DATA" add -A && git -C "$DATA" commit -q -m seed

# --merged without impact entry stops without mutating anything.
out=$("$BIN/ctx-archive" -w demo b1 --merged 2>&1); rc=$?
if [ $rc -ne 0 ] && [ -d "$DATA/workspaces/demo/b1" ] && [ -e "$S/wt/b1/.git" ] \
   && grep -q 'status: active' "$DATA/workspaces/demo/b1/HANDOFF.md" \
   && [ -z "$(git -C "$DATA" status --porcelain)" ]; then
  ok "archive stops when --merged has no impact entry"; else bad "archive impact gate rc=$rc $out"; fi

# Recording impact allows archiving.
printf '\n## ★ Impact: x\n' >> "$DATA/workspaces/demo/b1/history/2026-01-01-x.md"
out=$("$BIN/ctx-archive" -w demo b1 --merged 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ -d "$DATA/workspaces/demo/_archive/b1" ] && [ ! -e "$S/wt/b1/.git" ] \
   && [ "$msg" = "demo/b1: archive (merged)" ]; then
  ok "archive succeeds when impact entry exists"; else bad "archive with impact rc=$rc msg=$msg $out"; fi

# --no-impact bypasses the gate and marks the commit message.
out=$("$BIN/ctx-archive" -w demo b2 --merged --no-impact 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b2: archive (merged, no-impact)" ] && grep -q 'no-impact' <<<"$out"; then
  ok "archive --no-impact"; else bad "archive --no-impact rc=$rc msg=$msg $out"; fi

# --abandoned bypasses the impact gate.
out=$("$BIN/ctx-archive" -w demo b3 --abandoned 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b3: archive (abandoned)" ]; then
  ok "archive abandoned"; else bad "archive abandoned rc=$rc msg=$msg $out"; fi

# Detached HEAD detaches the worktree without deleting the HANDOFF branch.
git -C "$S/wt/b4" checkout -q --detach
out=$("$BIN/ctx-archive" -w demo b4 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$S/wt/b4/.git" ] && git -C "$S/repo" rev-parse -q --verify refs/heads/b4 >/dev/null \
   && grep -qxF 'ctx-archive: checkout is at detached HEAD, so HANDOFF branch b4 was not deleted.' <<<"$out" \
   && ! grep -q '^ctx-archive: deleted branch' <<<"$out"; then
  ok "archive detached HEAD detaches without deleting branch"; else bad "archive detached HEAD rc=$rc $out"; fi

# --archived commits only the targeted archive and leaves other dirty archives alone.
echo extra >> "$DATA/workspaces/demo/_archive/b1/history/2026-01-01-x.md"
echo other >> "$DATA/workspaces/demo/_archive/b2/history/2026-01-01-x.md"
out=$(cd /tmp && "$BIN/ctx-save" --archived demo/b1 "backfill" 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
files=$(git -C "$DATA" show --name-only --format= HEAD)
dirty=$(git -C "$DATA" status --porcelain)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b1: backfill" ] \
   && [ "$files" = "workspaces/demo/_archive/b1/history/2026-01-01-x.md" ] \
   && grep -q '_archive/b2' <<<"$dirty"; then
  ok "save --archived isolates scope"; else bad "save --archived rc=$rc msg=$msg files=$files dirty=$dirty $out"; fi

# Clean archive reports no changes.
out=$(cd /tmp && "$BIN/ctx-save" --archived demo/b1 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'no changes' <<<"$out"; then
  ok "save --archived no changes"; else bad "save --archived no changes rc=$rc $out"; fi

# Reject malformed or escaping --archived arguments.
for a in "demo" "demo/" "/b1" "demo/../b2" "../demo/b1" "demo/b1/x" "./b1" "demo/nope" ""; do
  out=$(cd /tmp && "$BIN/ctx-save" --archived "$a" 2>&1); rc=$?
  if [ $rc -ne 0 ]; then ok "save --archived rejects '$a'"; else bad "save --archived accepted '$a' $out"; fi
done
out=$(cd /tmp && "$BIN/ctx-save" --archived 2>&1); rc=$?
if [ $rc -ne 0 ]; then ok "save --archived rejects missing arg"; else bad "save --archived missing arg $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
