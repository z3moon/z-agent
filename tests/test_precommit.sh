#!/usr/bin/env bash
# Test the .githooks/pre-commit 5MB guard on unusual file names, staged blob sizes, and ctx-save.
#
# Usage  tests/test_precommit.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
SRC="$(cd "$BIN/.." && pwd -P)"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
# A user-level core.quotePath=false would hide the non-ASCII case.
export HOME=$S/home GIT_CONFIG_NOSYSTEM=1
export Z_AGENT_CONTEXT=$S/ctx
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME"
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
has() { case "$2" in *"$1"*) return 0 ;; esac; return 1; }

R=$S/repo
git init -q -b main "$R" && git -C "$R" commit -q --allow-empty -m seed
git -C "$R" config core.hooksPath "$SRC/.githooks"
head_is() { [ "$(git -C "$R" rev-parse HEAD)" = "$1" ]; }

# Each case resets to its starting commit so a wrongly accepted file cannot pair with the next one as a rename.
for n in "café.bin" "big file.bin" "line
break.bin" 'quote"back\slash.bin' "1:stage.bin"; do
  base=$(git -C "$R" rev-parse HEAD)
  head -c 6000000 /dev/zero > "$R/$n" && git -C "$R" add -A
  out=$(git -C "$R" commit -q -m big 2>&1); rc=$?
  if [ $rc -ne 0 ] && has "pre-commit: $n (6000000 bytes) exceeds" "$out" && head_is "$base"; then
    ok "pre-commit rejects a 6MB file named $(printf %q "$n")"
  else bad "pre-commit name $(printf %q "$n") rc=$rc $out"; fi
  git -C "$R" reset -q --hard "$base"
done

# The staged blob is what gets committed, so later edits to the working file must not change the verdict.
base=$(git -C "$R" rev-parse HEAD)
head -c 6000000 /dev/zero > "$R/shrunk.bin" && git -C "$R" add -A && : > "$R/shrunk.bin"
out=$(git -C "$R" commit -q -m big 2>&1); rc=$?
if [ $rc -ne 0 ] && has 'shrunk.bin (6000000 bytes)' "$out" && head_is "$base"; then
  ok "pre-commit sizes the staged blob when the working file shrank after git add"
else bad "pre-commit shrunk rc=$rc $out"; fi
git -C "$R" reset -q --hard "$base"

base=$(git -C "$R" rev-parse HEAD)
echo small > "$R/grown.bin" && git -C "$R" add -A && head -c 6000000 /dev/zero > "$R/grown.bin"
out=$(git -C "$R" commit -q -m small 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(git -C "$R" cat-file -s HEAD:grown.bin)" = 6 ]; then
  ok "pre-commit accepts a small staged blob whose working file grew after git add"
else bad "pre-commit grown rc=$rc $out"; fi
git -C "$R" reset -q --hard "$base"

base=$(git -C "$R" rev-parse HEAD)
head -c 5242880 /dev/zero > "$R/edge.bin" && git -C "$R" add -A
out1=$(git -C "$R" commit -q -m edge 2>&1); rc1=$?
head -c 1 /dev/zero >> "$R/edge.bin" && git -C "$R" add -A
edge=$(git -C "$R" rev-parse HEAD)
out=$(git -C "$R" commit -q -m over 2>&1); rc=$?
if [ $rc1 -eq 0 ] && [ $rc -ne 0 ] && has 'edge.bin (5242881 bytes)' "$out" && head_is "$edge"; then
  ok "pre-commit accepts exactly 5242880 bytes and rejects one byte more"
else bad "pre-commit limit rc1=$rc1 rc=$rc $out1 $out"; fi
git -C "$R" reset -q --hard "$base"

# A pure rename stores no new blob, so moving a large file committed earlier stays allowed,
# even when the user turned rename detection off.
base=$(git -C "$R" rev-parse HEAD)
head -c 6000000 /dev/zero > "$R/old.bin" && git -C "$R" add -A && git -C "$R" commit -q --no-verify -m forced
git -C "$R" mv old.bin moved.bin && git -C "$R" config diff.renames false
st=$(git -C "$R" diff --cached --name-status -M)
out=$(git -C "$R" commit -q -m move 2>&1); rc=$?
if has R100 "$st" && [ $rc -eq 0 ] && [ -z "$out" ]; then
  ok "pre-commit allows a pure rename of a 6MB file committed earlier"
else bad "pre-commit pure rename rc=$rc $st $out"; fi
git -C "$R" config --unset diff.renames && git -C "$R" reset -q --hard "$base"

# A rename with new content and a type change both store a new blob.
base=$(git -C "$R" rev-parse HEAD)
head -c 4000000 /dev/urandom > "$R/draft.bin" && git -C "$R" add -A && git -C "$R" commit -q -m draft
git -C "$R" mv draft.bin final.bin && head -c 2000000 /dev/urandom >> "$R/final.bin" && git -C "$R" add -A
st=$(git -C "$R" diff --cached --name-status)
before=$(git -C "$R" rev-parse HEAD)
out=$(git -C "$R" commit -q -m big 2>&1); rc=$?
if has R0 "$st" && [ $rc -ne 0 ] && has 'final.bin (6000000 bytes)' "$out" && head_is "$before"; then
  ok "pre-commit rejects a rename whose content grew to 6MB"
else bad "pre-commit edited rename rc=$rc $st $out"; fi
git -C "$R" reset -q --hard "$base"

base=$(git -C "$R" rev-parse HEAD)
ln -s nowhere "$R/kind.bin" && git -C "$R" add -A && git -C "$R" commit -q -m link
rm "$R/kind.bin" && head -c 6000000 /dev/zero > "$R/kind.bin" && git -C "$R" add -A
st=$(git -C "$R" diff --cached --name-status)
before=$(git -C "$R" rev-parse HEAD)
out=$(git -C "$R" commit -q -m big 2>&1); rc=$?
if has "$(printf 'T\tkind.bin')" "$st" && [ $rc -ne 0 ] && has 'kind.bin (6000000 bytes)' "$out" && head_is "$before"; then
  ok "pre-commit rejects a symlink replaced by a 6MB file"
else bad "pre-commit type change rc=$rc $st $out"; fi
git -C "$R" reset -q --hard "$base"

# git add -A records a nested clone as a gitlink, whose commit is not in this repo.
git init -q -b main "$R/nested" && git -C "$R/nested" commit -q --allow-empty -m n
git -C "$R" add -A 2>/dev/null
out=$(git -C "$R" commit -q -m gitlink 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -z "$out" ]; then
  ok "pre-commit passes a gitlink without errors"
else bad "pre-commit gitlink rc=$rc $out"; fi

# ctx-init wires the hook into the data repo. ctx-save commits with a pathspec, so the hook reads a temporary index.
git init -q -b main "$Z_AGENT_CONTEXT" && git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
git init -q -b main "$S/app" && git -C "$S/app" commit -q --allow-empty -m init
git -C "$S/app" worktree add -q -b w1 "$S/wt/w1" main
(cd "$S/wt/w1" && "$BIN/ctx-init" > /dev/null 2>&1)
C=$(python3 "$BIN/_ctx_links.py" get "$S/wt/w1" worktree)
head -c 6000000 /dev/zero > "$C/history/café.bin"
before=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
out=$(cd "$S/wt/w1" && "$BIN/ctx-save" "non-ascii big" 2>&1); rc=$?
if [ $rc -ne 0 ] && has "${C#"$Z_AGENT_CONTEXT"/}/history/café.bin (6000000 bytes)" "$out" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" = "$before" ] \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" diff --cached --name-only)" ]; then
  ok "ctx-save does not commit a 6MB file with a non-ASCII name"
else bad "ctx-save non-ascii rc=$rc $out"; fi
rm -f "$C/history/café.bin"

head -c 6000000 /dev/zero > "$C/workfiles/big.tsv"
before=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
out=$(cd "$S/wt/w1" && "$BIN/ctx-save" "big workfile" 2>&1); rc=$?
if [ $rc -ne 0 ] && has "${C#"$Z_AGENT_CONTEXT"/}/workfiles/big.tsv (6000000 bytes)" "$out" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" = "$before" ] \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" diff --cached --name-only)" ]; then
  ok "ctx-save rejects a 6MB file inside workfiles"
else bad "ctx-save workfiles 6MB rc=$rc $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
