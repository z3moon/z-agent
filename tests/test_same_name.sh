#!/usr/bin/env bash
# Test same-name context handling (B5) and archived-context prompts in ctx-start, ctx-init, and ctx-archive.
#
# Usage  tests/test_same_name.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
export HOME=$S/home
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

W=$Z_AGENT_CONTEXT/workspaces/repo
B="$(cd "$BIN" && pwd -P)"
P=$HOME/repo
mkdir -p "$HOME"
git init -q -b main "$Z_AGENT_CONTEXT" && git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
git init -q -b main "$P" && git -C "$P" commit -q --allow-empty -m init
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
data_head() { git -C "$Z_AGENT_CONTEXT" rev-parse HEAD; }
data_commit() { git -C "$Z_AGENT_CONTEXT" add -A && { git -C "$Z_AGENT_CONTEXT" diff --cached --quiet || git -C "$Z_AGENT_CONTEXT" commit -q -m "$1"; }; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
has_branch() { git -C "$P" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
fm() { sed -n "s/^$2: //p" "$1" | head -1; }
first() { head -1 <<<"$1"; }
footer_bytes() { sed -n 's/^--- ctx-start output \([0-9]*\) bytes.*/\1/p' <<<"$1"; }
st() {
  local d=$1
  shift
  (cd "$d" && "$BIN/ctx-start" "$@" >"$S/out" 2>"$S/err")
  rc=$?
  out=$(cat "$S/out")
  err=$(grep -v '^ctx: .* overridden by Z_AGENT_' "$S/err" || true)
}

# Recreate deleted worktree on the same branch
F=$S/wt/fix
HF=$W/fix/HANDOFF.md
git -C "$P" worktree add -q -b fix "$F" main
st "$F" --session s-old
if [ $rc -eq 0 ] && [ "$(readlink "$F/.agent-context")" = "$W/fix" ] && [ "$(fm "$HF" branch)" = fix ]; then
  ok "first worktree attaches normally"; else bad "first worktree rc=$rc $out $err"; fi
data_commit old
git -C "$P" worktree remove --force "$F"
git -C "$P" worktree add -q "$F" fix
cp "$HF" "$S/hf.before"; before=$(data_head)
st "$F" --session s-new
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/fix, same branch)" ] \
   && grep -qxF "Existing context: $W/fix (branch fix, status active, updated $(fm "$HF" updated))" <<<"$out" \
   && grep -qxF "Current worktree: $F (branch fix). No link exists, so nothing was written." <<<"$out" \
   && grep -qxF "  1. Continue here: $B/ctx-start --session s-new --existing continue" <<<"$out" \
   && grep -qxF "  2. Archive the existing context and start fresh: follow the archive flow with $B/ctx-archive -w repo fix --merged|--abandoned, then run $B/ctx-start --session s-new --existing fresh" <<<"$out" \
   && grep -qxF "  3. Keep the existing context and start fresh (fix-2): $B/ctx-start --session s-new --existing keep" <<<"$out" \
   && grep -q '^--- workspace AGENTS.md' <<<"$out" && ! grep -q '^--- promotion triggers' <<<"$out" \
   && ! grep -q '^--- Files to read' <<<"$out" && [ -z "$err" ]; then
  ok "same branch lists Continue first"; else bad "same branch rc=$rc $out $err"; fi
if [ ! -e "$F/.agent-context" ] && [ ! -L "$F/.agent-context" ] && cmp -s "$HF" "$S/hf.before" \
   && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ] && [ ! -e "$W/fix-2" ]; then
  ok "writes nothing before user chooses"; else bad "dirty before choice [$(data_status)]"; fi
n=$(footer_bytes "$out"); real=$(wc -c <"$S/out" | tr -d ' ')
if [ -n "$n" ] && [ "$n" = "$real" ]; then
  ok "footer byte count matches actual output ($real)"; else bad "byte count shown=[$n] real=$real"; fi

out=$(cd "$F" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -qF -- "$B/ctx-init --existing continue" <<<"$out" && grep -qF -- "$B/ctx-init --existing keep" <<<"$out" \
   && grep -qF -- "$B/ctx-archive -w repo fix --merged|--abandoned, then $B/ctx-init --existing fresh" <<<"$out" \
   && [ ! -L "$F/.agent-context" ] && cmp -s "$HF" "$S/hf.before" && [ -z "$(data_status)" ]; then
  ok "direct ctx-init also stops before attaching"; else bad "direct ctx-init rc=$rc $out"; fi

st "$F" --session s-new --existing continue
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/fix" ] && grep -qxF "ctx-init: $W/fix (continuing existing context)" <<<"$out" \
   && grep -qx 'ctx-session: s-new added' <<<"$out" && [ "$(readlink "$F/.agent-context")" = "$W/fix" ] \
   && [ "$(fm "$HF" branch)" = fix ] && grep -q '^--- promotion triggers' <<<"$out"; then
  ok "--existing continue attaches to existing context"; else bad "continue rc=$rc $out $err"; fi
st "$F" --session s-new --existing continue
if [ $rc -eq 0 ] && grep -qx 'ctx-session: s-new already present' <<<"$out" && ! grep -q '^ctx-init' <<<"$out"; then
  ok "ignores --existing once symlink exists"; else bad "rerun rc=$rc $out $err"; fi

# Same basename on a different branch
data_commit cont
cp "$HF" "$S/hf.cont"
git -C "$P" worktree remove --force "$F"
F2=$S/wt2/fix
H2=$W/fix-2/HANDOFF.md
git -C "$P" worktree add -q -b other "$F2" main
st "$F2"
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/fix, different branch)" ] \
   && grep -qxF "Current worktree: $F2 (branch other). No link exists, so nothing was written." <<<"$out" \
   && grep -qxF "  1. Archive the existing context and start fresh: follow the archive flow with $B/ctx-archive -w repo fix --merged|--abandoned, then run $B/ctx-start --existing fresh" <<<"$out" \
   && grep -qxF "  2. Continue here: $B/ctx-start --existing continue" <<<"$out" \
   && grep -qxF "  3. Keep the existing context and start fresh (fix-2): $B/ctx-start --existing keep" <<<"$out"; then
  ok "different branch lists Archive first and omits --session when absent"; else bad "different branch rc=$rc $out $err"; fi

st "$F2" --session s-2 --existing keep
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/fix-2" ] && grep -qxF "ctx-init: $W/fix-2 (new context, keeping fix)" <<<"$out" \
   && [ "$(readlink "$F2/.agent-context")" = "$W/fix-2" ] && [ "$(fm "$H2" branch_dir)" = fix-2 ] \
   && [ "$(fm "$H2" branch)" = other ] && [ -z "$(fm "$H2" issue)" ] && grep -qx 'ctx-session: s-2 added' <<<"$out" \
   && grep -qx 'branch_dir: fix-2' <<<"$out" && cmp -s "$HF" "$S/hf.cont" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" log -1 --format=%s -- workspaces/repo/fix-2)" = "repo/fix-2: bootstrap" ]; then
  ok "--existing keep creates fix-2 and leaves fix untouched"; else bad "keep rc=$rc $out $err"; fi

echo note >> "$F2/.agent-context/HANDOFF.md"
echo other-session >> "$HF"
out=$(cd "$F2" && "$BIN/ctx-save" "keep save" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "repo/fix-2: keep save" ] && [ "$files" = "workspaces/repo/fix-2/HANDOFF.md" ] \
   && grep -q 'workspaces/repo/fix/HANDOFF.md' <<<"$(data_status)"; then
  ok "fix-2 worktree saves under fix-2"; else bad "fix-2 save rc=$rc files=[$files] $out"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- workspaces/repo/fix/HANDOFF.md

# Archiving detaches only worktrees linked to the archived context
out=$(cd "$F2" && "$BIN/ctx-archive" -w repo fix --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -d "$W/_archive/fix" ] && [ ! -e "$W/fix" ] && [ -f "$F2/.git" ] \
   && [ "$(readlink "$F2/.agent-context")" = "$W/fix-2" ] && has_branch other && has_branch fix \
   && grep -qxF "ctx-archive: leaving checkout $F2 untouched (not linked to this context)" <<<"$out" \
   && ! grep -q 'already gone' <<<"$out" && [ "$(fm "$W/_archive/fix/HANDOFF.md" status)" = abandoned ] \
   && [ "$(last_msg)" = "repo/fix: archive (abandoned)" ]; then
  ok "archiving old fix does not detach worktree linked to fix-2"; else bad "archive old fix rc=$rc $out"; fi

F3=$S/wt3/fix
git -C "$P" worktree add -q -b third "$F3" main
st "$F3" --session s-3
data_commit third
out=$(cd /tmp && "$BIN/ctx-archive" -w repo fix --abandoned 2>&1); rc=$?
A2=$W/_archive/fix-2/HANDOFF.md
if [ $rc -eq 0 ] && grep -qxF 'ctx-archive: fix -> _archive/fix-2 (abandoned)' <<<"$out" \
   && [ "$(fm "$A2" branch_dir)" = fix ] && [ "$(fm "$A2" branch)" = third ] && [ "$(fm "$W/_archive/fix/HANDOFF.md" branch)" = fix ] \
   && [ ! -e "$F3/.git" ] && [ ! -L "$F3/.agent-context" ] && ! has_branch third \
   && grep -qxF "ctx-archive: leaving checkout $F2 untouched (not linked to this context)" <<<"$out" \
   && [ -f "$F2/.git" ] && [ -z "$(data_status)" ]; then
  ok "colliding archive gets -2 while preserving HANDOFF branch_dir and branch"; else bad "archive -2 rc=$rc $out [$(data_status)]"; fi

mkdir -p "$W/fix/history"
printf -- '---\nbranch_dir: fix\nbranch: gone\nstatus: active\nupdated: 2000-01-01\n---\n' > "$W/fix/HANDOFF.md"
out=$(cd /tmp && "$BIN/ctx-archive" -w repo fix --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF 'ctx-archive: fix -> _archive/fix-3 (abandoned)' <<<"$out" && [ "$(fm "$W/_archive/fix-3/HANDOFF.md" branch)" = gone ] \
   && [ -f "$F2/.git" ]; then
  ok "next collision gets -3"; else bad "archive -3 rc=$rc $out"; fi

out=$(cd "$F2" && "$BIN/ctx-archive" fix-2 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF 'ctx-archive: fix-2 -> _archive/fix-2-2 (abandoned)' <<<"$out" \
   && grep -qxF "ctx-archive: removed link $F2/.agent-context" <<<"$out" && [ ! -e "$F2/.git" ] && [ ! -L "$F2/.agent-context" ] \
   && [ -d "$F2" ] && ! has_branch other && [ "$(fm "$W/_archive/fix-2-2/HANDOFF.md" branch_dir)" = fix-2 ]; then
  ok "fix-2 finds and detaches its linked checkout"; else bad "fix-2 archive rc=$rc $out"; fi

# Archive-and-fresh does not detach an unlinked checkout sharing the same basename
F4=$S/wt4/b5
git -C "$P" worktree add -q -b b5 "$F4" main
st "$F4" --session s-4
data_commit b5
git -C "$P" worktree remove --force "$F4"
git -C "$P" worktree add -q "$F4" b5
st "$F4" --session s-5
first4=$(first "$out")
out=$(cd "$F4" && "$BIN/ctx-archive" -w repo b5 --abandoned 2>&1); rc=$?
if [ "$first4" = "ctx-start: choose how to handle existing context (repo/b5, same branch)" ] && [ $rc -eq 0 ] \
   && [ -d "$W/_archive/b5" ] && [ -f "$F4/.git" ] && has_branch b5 \
   && grep -qxF "ctx-archive: leaving checkout $F4 untouched (not linked to this context)" <<<"$out" && ! grep -q 'already gone' <<<"$out"; then
  ok "unlinked same-name checkout is left untouched during archive"; else bad "unlinked checkout [$first4] rc=$rc $out"; fi
st "$F4" --session s-5 --existing fresh
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/b5" ] && grep -qxF "ctx-init: $W/b5 (new context, keeping _archive/b5)" <<<"$out" \
   && [ "$(readlink "$F4/.agent-context")" = "$W/b5" ] && [ "$(fm "$W/b5/HANDOFF.md" status)" = active ]; then
  ok "ctx-start after archive creates fresh context"; else bad "start after archive rc=$rc $out $err"; fi

# Continuing on a different branch protects both branches on archive
G=$S/wt5/g
git -C "$P" worktree add -q -b gfix "$G" main
st "$G" --session s-g
data_commit g
git -C "$P" worktree remove --force "$G"
git -C "$P" worktree add -q -b gother "$G" main
st "$G" --session s-g2 --existing continue
first5=$(first "$out")
out=$(cd /tmp && "$BIN/ctx-archive" -w repo g --abandoned 2>&1); rc=$?
if [ "$first5" = "ctx-start: repo/g" ] && [ $rc -eq 0 ] && [ -d "$W/_archive/g" ] && [ ! -e "$G/.git" ] && [ -d "$G" ] \
   && grep -qxF "ctx-archive: detached worktree $G" <<<"$out" && has_branch gfix && has_branch gother \
   && grep -qxF 'ctx-archive: checkout branch gother differs from HANDOFF branch gfix, so no branch was deleted.' <<<"$out" \
   && ! grep -q '^ctx-archive: deleted branch' <<<"$out"; then
  ok "mismatched checkout branch detaches without deleting either branch"; else bad "branch mismatch [$first5] rc=$rc $out"; fi

# ctx-start asks before starting fresh in a checkout whose context was archived (here with --keep-worktree)
K=$S/wt6/kw
git -C "$P" worktree add -q -b kw "$K" main
st "$K" --session s-k
data_commit kw
out=$(cd "$K" && "$BIN/ctx-archive" kw --abandoned --keep-worktree 2>&1); rca=$?
before=$(data_head)
st "$K" --session s-k2
if [ $rca -eq 0 ] && [ $rc -eq 0 ] \
   && [ "$(first "$out")" = "ctx-start: confirm starting fresh (repo/kw, archived context matches this checkout)" ] \
   && grep -qxF "Archived context: $W/_archive/kw (branch kw, status abandoned, updated $(date +%F))" <<<"$out" \
   && grep -qxF "Current worktree: $K (branch kw). No link exists, so nothing was written." <<<"$out" \
   && grep -qxF "  Yes: run $B/ctx-start --session s-k2 --existing fresh" <<<"$out" \
   && grep -q '^--- workspace AGENTS.md' <<<"$out" && ! grep -q '^--- promotion triggers' <<<"$out" \
   && [ ! -L "$K/.agent-context" ] && [ ! -e "$W/kw" ] && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ] \
   && [ -z "$err" ]; then
  ok "archived context of this checkout prompts instead of bootstrapping"; else bad "archived prompt rca=$rca rc=$rc $out $err"; fi
out=$(cd "$K" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -qxF "  $W/_archive/kw" <<<"$out" && grep -qF -- "$B/ctx-init --existing fresh" <<<"$out" \
   && [ ! -L "$K/.agent-context" ] && [ ! -e "$W/kw" ] && [ -z "$(data_status)" ]; then
  ok "direct ctx-init also stops on an archived context"; else bad "archived ctx-init rc=$rc $out"; fi
st "$K" --session s-k2 --existing fresh
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/kw" ] && grep -qxF "ctx-init: $W/kw (new context, keeping _archive/kw)" <<<"$out" \
   && [ "$(readlink "$K/.agent-context")" = "$W/kw" ] && [ "$(fm "$W/kw/HANDOFF.md" status)" = active ] \
   && [ "$(fm "$W/_archive/kw/HANDOFF.md" status)" = abandoned ]; then
  ok "--existing fresh starts a new context beside the archived one"; else bad "fresh rc=$rc $out $err"; fi

M1=$S/wt7/bm
git -C "$P" worktree add -q -b bm "$M1" main
st "$M1" --session s-m
data_commit bm
(cd "$M1" && "$BIN/ctx-archive" bm --abandoned --keep-worktree >/dev/null 2>&1)
git -C "$P" worktree remove --force "$M1"
git -C "$P" worktree add -q "$S/wt8/bm" bm
st "$S/wt8/bm" --session s-m2
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm starting fresh (repo/bm, archived context matches this checkout)" ] \
   && grep -qxF "Archived context: $W/_archive/bm (branch bm, status abandoned, updated $(date +%F))" <<<"$out"; then
  ok "archived context on the same branch matches from another path"; else bad "branch match rc=$rc $out $err"; fi
git -C "$P" worktree add -q -b bm-other "$S/wt9/bm" main
st "$S/wt9/bm" --session s-m3
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/bm" ] && grep -qxF "ctx-init: $W/bm" <<<"$out"; then
  ok "archived context on another path and branch does not match"; else bad "no match rc=$rc $out $err"; fi

# Output budget during choice prompt
data_commit budget-before
git -C "$P" worktree remove --force "$F4"
git -C "$P" worktree add -q "$F4" b5
AG=$W/AGENTS.md
cp "$AG" "$S/ag.orig"
{ printf '# repo\n\n'; for i in $(seq 1 300); do printf -- '- line %03d padding padding padding padding\n' "$i"; done; } > "$AG"
PGW=$W/00_playground/ctx-start-workspace.txt
st "$F4" --session s-6
bytes=$(wc -c <"$S/out" | tr -d ' '); lines=$(wc -l <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$bytes" -le 9000 ] && [ "$lines" -le 240 ] && grep -qF "1. $PGW (" <<<"$out" \
   && grep -q '^  3\. Keep the existing' <<<"$out" && ! grep -q 'line 150' <<<"$out" && [ -f "$PGW" ] \
   && [ ! -L "$F4/.agent-context" ]; then
  ok "choice prompt enforces budget and spills workspace output ($bytes bytes, $lines lines)"
else bad "choice budget rc=$rc bytes=$bytes lines=$lines $(head -12 "$S/out")"; fi
cp "$S/ag.orig" "$AG"

# Invalid --existing usage
git -C "$P" worktree add -q -b fresh "$S/wt/fresh" main
st "$S/wt/fresh" --existing keep
if [ $rc -ne 0 ] && grep -q -- '--existing is only used when' <<<"$out" && [ ! -L "$S/wt/fresh/.agent-context" ] \
   && [ ! -e "$W/fresh" ]; then
  ok "rejects --existing when no collision exists"; else bad "no collision rc=$rc $out $err"; fi
st "$S/wt/fresh" --existing bogus
if [ $rc -ne 0 ] && grep -q 'continue, keep, or fresh' <<<"$err" && [ ! -L "$S/wt/fresh/.agent-context" ]; then
  ok "rejects unknown --existing value"; else bad "--existing value rc=$rc $out $err"; fi

# Collision with topic or non-context directory
(cd "$P" && "$BIN/ctx-init" --on --topic t1 >/dev/null 2>&1)
data_commit topic
git -C "$P" worktree add -q -b t1-branch "$S/wt/t1" main
before=$(data_head)
st "$S/wt/t1" --session s-t
out2=$(cd "$S/wt/t1" && "$BIN/ctx-init" --existing keep 2>&1); rc2=$?
if [ $rc -ne 0 ] && grep -q 'is a dir-mode topic' <<<"$out" && grep -q 'ctx-init stopped' <<<"$out" \
   && [ $rc2 -ne 0 ] && grep -q 'is a dir-mode topic' <<<"$out2" && [ ! -L "$S/wt/t1/.agent-context" ] \
   && [ ! -e "$W/t1-2" ] && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ]; then
  ok "stops without writing when name collides with a topic"; else bad "topic collision rc=$rc/$rc2 $out $out2"; fi
mkdir -p "$W/lessons"; printf 'x\n' > "$W/lessons/L1-x.md"
for name in lessons _archive; do
  git -C "$P" worktree add -q -b "wt-$name" "$S/wt/$name" main
  st "$S/wt/$name" --session s-x
  if [ $rc -ne 0 ] && grep -q 'is not a context' <<<"$out" && [ ! -L "$S/wt/$name/.agent-context" ]; then
    ok "stops when name collides with non-context ($name)"; else bad "non-context $name rc=$rc $out $err"; fi
done

st "$P" --existing keep
out2=$(cd "$P" && "$BIN/ctx-init" --on --existing keep 2>&1); rc2=$?
if [ $rc -ne 0 ] && grep -q -- '--existing is only used in worktrees' <<<"$err" && [ $rc2 -ne 0 ]; then
  ok "rejects --existing in dir mode"; else bad "dir mode --existing rc=$rc/$rc2 $out $err $out2"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
