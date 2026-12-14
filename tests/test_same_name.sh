#!/usr/bin/env bash
# Test same-name context handling (B5) and archived-context prompts in ctx-start, ctx-init, and ctx-archive.
#
# Usage  tests/test_same_name.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
PROTO="$(cd "$BIN/.." && pwd -P)/rules/attached/agent_context.md"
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
bnd() { python3 "$BIN/_ctx_links.py" get "$1" worktree; }
unbnd() { python3 "$BIN/_ctx_links.py" remove "$1" worktree >/dev/null; }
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
if [ $rc -eq 0 ] && [ "$(bnd "$F")" = "$W/fix" ] && [ "$(fm "$HF" branch)" = fix ]; then
  ok "first worktree attaches normally"; else bad "first worktree rc=$rc $out $err"; fi
data_commit old
git -C "$P" worktree remove --force "$F"
git -C "$P" worktree add -q "$F" fix
cp "$HF" "$S/hf.before"; before=$(data_head)
st "$F" --session s-new
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/fix, same branch)" ] \
   && grep -qxF "Existing context: $W/fix (branch fix, status active, updated $(fm "$HF" updated))" <<<"$out" \
   && grep -qxF "Current worktree: $F (branch fix). No binding exists, so nothing was written." <<<"$out" \
   && grep -qxF "  1. Continue here: $B/ctx-start --session s-new --existing continue" <<<"$out" \
   && grep -qxF "  2. Archive the existing context and start fresh: follow the archive flow with $B/ctx-archive -w repo fix --merged|--abandoned, then run $B/ctx-start --session s-new --existing fresh" <<<"$out" \
   && grep -qxF "  3. Keep the existing context and start fresh (fix-2): $B/ctx-start --session s-new --existing keep" <<<"$out" \
   && grep -q '^--- workspace AGENTS.md' <<<"$out" && ! grep -q '^--- promotion triggers' <<<"$out" \
   && [ "$(sed -n '/^--- Files to read/,/^$/p' <<<"$out" | grep '^[0-9]')" = "1. $PROTO (agent-context protocol, follow its Choice Prompts section)" ] && ! grep -q '^Status line: ' <<<"$out" && [ -z "$err" ]; then
  ok "same branch lists Continue first"; else bad "same branch rc=$rc $out $err"; fi
if [ -z "$(bnd "$F")" ] && [ ! -e "$F/.agent-context" ] && cmp -s "$HF" "$S/hf.before" \
   && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ] && [ ! -e "$W/fix-2" ]; then
  ok "writes nothing before user chooses"; else bad "dirty before choice [$(data_status)]"; fi
n=$(footer_bytes "$out"); real=$(wc -c <"$S/out" | tr -d ' ')
if [ -n "$n" ] && [ "$n" = "$real" ]; then
  ok "footer byte count matches actual output ($real)"; else bad "byte count shown=[$n] real=$real"; fi

out=$(cd "$F" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -qF -- "$B/ctx-init --existing continue" <<<"$out" && grep -qF -- "$B/ctx-init --existing keep" <<<"$out" \
   && grep -qF -- "$B/ctx-archive -w repo fix --merged|--abandoned, then $B/ctx-init --existing fresh" <<<"$out" \
   && [ -z "$(bnd "$F")" ] && cmp -s "$HF" "$S/hf.before" && [ -z "$(data_status)" ]; then
  ok "direct ctx-init also stops before attaching"; else bad "direct ctx-init rc=$rc $out"; fi

st "$F" --session s-new --existing continue
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/fix" ] && grep -qxF "ctx-init: $W/fix (continuing existing context)" <<<"$out" \
   && grep -qx 'ctx-session: s-new added' <<<"$out" && [ "$(bnd "$F")" = "$W/fix" ] \
   && grep -qxF 'Status line: z-agent: on repo/fix (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
   && [ "$(fm "$HF" branch)" = fix ] && grep -q '^--- promotion triggers' <<<"$out"; then
  ok "--existing continue attaches to existing context"; else bad "continue rc=$rc $out $err"; fi
st "$F" --session s-new --existing continue
if [ $rc -eq 0 ] && grep -qx 'ctx-session: s-new already present' <<<"$out" && ! grep -q '^ctx-init' <<<"$out"; then
  ok "ignores --existing once binding exists"; else bad "rerun rc=$rc $out $err"; fi

# Same basename on a different branch
data_commit cont
cp "$HF" "$S/hf.cont"
git -C "$P" worktree remove --force "$F"
F2=$S/wt2/fix
H2=$W/fix-2/HANDOFF.md
git -C "$P" worktree add -q -b other "$F2" main
st "$F2"
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/fix, different branch)" ] \
   && grep -qxF "Current worktree: $F2 (branch other). No binding exists, so nothing was written." <<<"$out" \
   && grep -qxF "  1. Archive the existing context and start fresh: follow the archive flow with $B/ctx-archive -w repo fix --merged|--abandoned, then run $B/ctx-start --existing fresh" <<<"$out" \
   && grep -qxF "  2. Continue here: $B/ctx-start --existing continue" <<<"$out" \
   && grep -qxF "  3. Keep the existing context and start fresh (fix-2): $B/ctx-start --existing keep" <<<"$out"; then
  ok "different branch lists Archive first and omits --session when absent"; else bad "different branch rc=$rc $out $err"; fi

st "$F2" --session s-2 --existing keep
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/fix-2" ] && grep -qxF "ctx-init: $W/fix-2 (new context, keeping fix)" <<<"$out" \
   && [ "$(bnd "$F2")" = "$W/fix-2" ] && [ "$(fm "$H2" branch_dir)" = fix-2 ] \
   && [ "$(fm "$H2" branch)" = other ] && [ -z "$(fm "$H2" issue)" ] && grep -qx 'ctx-session: s-2 added' <<<"$out" \
   && grep -qx 'branch_dir: fix-2' <<<"$out" && cmp -s "$HF" "$S/hf.cont" \
   && grep -qxF 'Status line: z-agent: on repo/fix-2 (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" log -2 --format=%s -- workspaces/repo/fix-2 | tr '\n' '|')" = "repo/fix-2: session s-2|repo/fix-2: bootstrap|" ]; then
  ok "--existing keep creates fix-2 and leaves fix untouched"; else bad "keep rc=$rc $out $err"; fi

echo note >> "$W/fix-2/HANDOFF.md"
echo other-session >> "$HF"
out=$(cd "$F2" && "$BIN/ctx-save" "keep save" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "repo/fix-2: keep save" ] && [ "$files" = "workspaces/repo/fix-2/HANDOFF.md" ] \
   && grep -q 'workspaces/repo/fix/HANDOFF.md' <<<"$(data_status)"; then
  ok "fix-2 worktree saves under fix-2"; else bad "fix-2 save rc=$rc files=[$files] $out"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- workspaces/repo/fix/HANDOFF.md

# Archiving detaches only worktrees bound to the archived context
out=$(cd "$F2" && "$BIN/ctx-archive" -w repo fix --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -d "$W/_archive/fix" ] && [ ! -e "$W/fix" ] && [ -f "$F2/.git" ] \
   && [ "$(bnd "$F2")" = "$W/fix-2" ] && has_branch other && has_branch fix \
   && grep -qxF "ctx-archive: leaving checkout $F2 untouched (not linked to this context)" <<<"$out" \
   && ! grep -q 'already gone' <<<"$out" && [ "$(fm "$W/_archive/fix/HANDOFF.md" status)" = abandoned ] \
   && [ "$(last_msg)" = "repo/fix: archive (abandoned)" ]; then
  ok "archiving old fix does not detach worktree bound to fix-2"; else bad "archive old fix rc=$rc $out"; fi

F3=$S/wt3/fix
git -C "$P" worktree add -q -b third "$F3" main
st "$F3" --session s-3
data_commit third
out=$(cd /tmp && "$BIN/ctx-archive" -w repo fix --abandoned 2>&1); rc=$?
A2=$W/_archive/fix-2/HANDOFF.md
if [ $rc -eq 0 ] && grep -qxF 'ctx-archive: fix -> _archive/fix-2 (abandoned)' <<<"$out" \
   && [ "$(fm "$A2" branch_dir)" = fix ] && [ "$(fm "$A2" branch)" = third ] && [ "$(fm "$W/_archive/fix/HANDOFF.md" branch)" = fix ] \
   && [ ! -e "$F3/.git" ] && [ -z "$(bnd "$F3")" ] && ! has_branch third \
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
   && grep -qxF "ctx-archive: removed binding $F2" <<<"$out" && [ ! -e "$F2/.git" ] && [ -z "$(bnd "$F2")" ] \
   && [ -d "$F2" ] && ! has_branch other && [ "$(fm "$W/_archive/fix-2-2/HANDOFF.md" branch_dir)" = fix-2 ]; then
  ok "fix-2 finds and detaches its bound checkout"; else bad "fix-2 archive rc=$rc $out"; fi

# Archive-and-fresh does not detach an unbound checkout sharing the same basename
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
  ok "unbound same-name checkout is left untouched during archive"; else bad "unlinked checkout [$first4] rc=$rc $out"; fi
st "$F4" --session s-5 --existing fresh
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/b5" ] && grep -qxF "ctx-init: $W/b5 (new context, keeping _archive/b5)" <<<"$out" \
   && [ "$(bnd "$F4")" = "$W/b5" ] && [ "$(fm "$W/b5/HANDOFF.md" status)" = active ]; then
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
   && grep -qxF "Current worktree: $K (branch kw). No binding exists, so nothing was written." <<<"$out" \
   && grep -qxF "  Restore kw here: run $B/ctx-restore -w repo kw --worktree $K --reason \"<why, in the user's words>\", then run $B/ctx-start --session s-k2" <<<"$out" \
   && grep -qxF "  Start fresh: run $B/ctx-start --session s-k2 --existing fresh" <<<"$out" \
   && grep -q '^--- workspace AGENTS.md' <<<"$out" && ! grep -q '^--- promotion triggers' <<<"$out" \
   && [ "$(sed -n '/^--- Files to read/,/^$/p' <<<"$out" | grep '^[0-9]')" = "1. $PROTO (agent-context protocol, follow its Choice Prompts section)" ] \
   && [ -z "$(bnd "$K")" ] && [ ! -e "$W/kw" ] && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ] \
   && ! grep -q '^Status line: ' <<<"$out" \
   && [ -z "$err" ]; then
  ok "archived context of this checkout prompts instead of bootstrapping"; else bad "archived prompt rca=$rca rc=$rc $out $err"; fi
out=$(cd "$K" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -qxF "  $W/_archive/kw" <<<"$out" && grep -qF -- "$B/ctx-init --existing fresh" <<<"$out" \
   && grep -qF -- "Restore: $B/ctx-restore -w repo <archive-name> --worktree $K --reason" <<<"$out" \
   && [ -z "$(bnd "$K")" ] && [ ! -e "$W/kw" ] && [ -z "$(data_status)" ]; then
  ok "direct ctx-init also stops on an archived context"; else bad "archived ctx-init rc=$rc $out"; fi
st "$K" --session s-k2 --existing fresh
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/kw" ] && grep -qxF "ctx-init: $W/kw (new context, keeping _archive/kw)" <<<"$out" \
   && [ "$(bnd "$K")" = "$W/kw" ] && [ "$(fm "$W/kw/HANDOFF.md" status)" = active ] \
   && grep -qxF 'Status line: z-agent: on repo/kw (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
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
PGW=$(python3 - "$HOME/.local/state/z-agent/spill" repo/b5 workspace s-6 <<'PY'
import hashlib, os, re, sys
d, name, kind, sid = sys.argv[1:5]
p = re.sub(r"[^A-Za-z0-9._-]", "_", name).lstrip(".")[:71] or "ctx"
h = hashlib.sha256(name.encode("utf-8")).hexdigest()[:8]
print(os.path.join(d, "ctx-start-%s-%s-%s-%s.txt" % (p, h, kind, sid)))
PY
)
st "$F4" --session s-6
bytes=$(wc -c <"$S/out" | tr -d ' '); lines=$(wc -l <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$bytes" -le 9000 ] && [ "$lines" -le 240 ] && grep -qF "1. $PGW (" <<<"$out" \
   && grep -q '^  3\. Keep the existing' <<<"$out" && ! grep -q 'line 150' <<<"$out" && [ -f "$PGW" ] \
   && [ ! -L "$F4/.agent-context" ] && [ ! -e "$W/00_playground" ] && [ ! -e "$W/workfiles" ]; then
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
mkdir -p "$W/_lessons"; printf 'x\n' > "$W/_lessons/L1-x.md"
for name in _lessons _archive; do
  git -C "$P" worktree add -q -b "wt-$name" "$S/wt/$name" main
  st "$S/wt/$name" --session s-x
  if [ $rc -ne 0 ] && grep -q 'is not a context' <<<"$out" && [ ! -L "$S/wt/$name/.agent-context" ]; then
    ok "stops when name collides with non-context ($name)"; else bad "non-context $name rc=$rc $out $err"; fi
done

st "$P" --existing keep
out2=$(cd "$P" && "$BIN/ctx-init" --on --existing keep 2>&1); rc2=$?
if [ $rc -ne 0 ] && grep -q -- '--existing is only used in worktrees' <<<"$err" && [ $rc2 -ne 0 ]; then
  ok "rejects --existing in dir mode"; else bad "dir mode --existing rc=$rc/$rc2 $out $err $out2"; fi

# Kept <name>-N survives git clean -fdx intact, and recovers from missing binding via HANDOFF matching
KA=$S/wt-k1/kept
KB=$S/wt-k2/kept
git -C "$P" worktree add -q -b kept-a "$KA" main
st "$KA" --session ka-1
data_commit kept-a
git -C "$P" worktree remove --force "$KA"
git -C "$P" worktree add -q -b kept-b "$KB" main
st "$KB" --session kb-1 --existing keep
printf 'B-only note\n' >> "$W/kept-2/TODO.md"
data_commit kept-b
cp "$W/kept/HANDOFF.md" "$S/kept1.before"
cp "$W/kept-2/HANDOFF.md" "$S/kept2.before"
git -C "$KB" clean -fdxq
if [ "$(bnd "$KB")" = "$W/kept-2" ]; then
  ok "git clean -fdx preserves kept-2 binding intact"
else bad "git clean broke kept-2 binding=[$(bnd "$KB")]"; fi
unbnd "$KB"
before=$(data_head)
st "$KB" --session kb-2
if [ $rc -eq 0 ] && [ -z "$(bnd "$KB")" ] \
   && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/kept-2, same branch)" ] \
   && grep -qxF "Existing context: $W/kept-2 (branch kept-b, status active, updated $(fm "$W/kept-2/HANDOFF.md" updated))" <<<"$out" \
   && grep -qxF "  1. Continue here: $B/ctx-start --session kb-2 --existing continue" <<<"$out" \
   && grep -qxF "  2. Archive the existing context and start fresh: follow the archive flow with $B/ctx-archive -w repo kept-2 --merged|--abandoned, then run $B/ctx-start --session kb-2 --existing fresh" <<<"$out" \
   && grep -qxF "  3. Keep the existing context and start fresh (kept-3): $B/ctx-start --session kb-2 --existing keep" <<<"$out" \
   && cmp -s "$W/kept/HANDOFF.md" "$S/kept1.before" && cmp -s "$W/kept-2/HANDOFF.md" "$S/kept2.before" \
   && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ]; then
  ok "unbound kept-2 surfaces kept-2 in choices via HANDOFF matching"
else bad "clean kept-2 rc=$rc $out $err"; fi

out=$(cd "$KB" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -qF "context repo/kept-2 already exists" <<<"$out" \
   && grep -qF "keep and fresh (kept-3)" <<<"$out" && [ -z "$(bnd "$KB")" ] && [ -z "$(data_status)" ]; then
  ok "direct ctx-init also surfaces kept-2 and kept-3 without writing"
else bad "direct ctx-init kept-2 rc=$rc $out"; fi

st "$KB" --session kb-2 --existing continue
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/kept-2" ] \
   && [ "$(bnd "$KB")" = "$W/kept-2" ] \
   && grep -qF 'B-only note' "$W/kept-2/TODO.md" \
   && cmp -s "$W/kept/HANDOFF.md" "$S/kept1.before"; then
  ok "--existing continue reattaches to kept-2 without touching kept"
else bad "continue kept-2 rc=$rc $out $err"; fi

# --existing keep from an unbound kept-2 creates kept-3 without setting the issue field
unbnd "$KB"
st "$KB" --session kb-3 --existing keep
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/kept-3" ] \
   && [ "$(bnd "$KB")" = "$W/kept-3" ] \
   && [ "$(fm "$W/kept-3/HANDOFF.md" branch_dir)" = kept-3 ] \
   && [ -z "$(fm "$W/kept-3/HANDOFF.md" issue)" ] && [ ! -e "$W/kept-2-2" ]; then
  ok "--existing keep from matched kept-2 creates kept-3 with empty issue"
else bad "keep from kept-2 rc=$rc $out $err"; fi
(cd "$KB" && "$BIN/ctx-archive" kept-3 --abandoned --keep-worktree >/dev/null 2>&1)

# Matching handles reused worktree path (branch breaks tie), path-only, branch-only, and missing base context
DR=$S/wt-dup/dup
git -C "$P" worktree add -q -b dup-a "$DR" main
st "$DR" --session da-1
data_commit dup-a
git -C "$P" worktree remove --force "$DR"
git -C "$P" worktree add -q -b dup-b "$DR" main
st "$DR" --session db-1 --existing keep
data_commit dup-b
unbnd "$DR"
st "$DR" --session db-2
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/dup-2, same branch)" ]; then
  ok "reused worktree path breaks tie by branch to match dup-2"
else bad "reused path tie rc=$rc $out $err"; fi

git -C "$DR" checkout -q --detach
st "$DR" --session db-3
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/dup-2, different branch)" ]; then
  ok "detached HEAD on reused path prefers newest kept context (dup-2)"
else bad "detached reused path rc=$rc $out $err"; fi

git -C "$P" worktree remove --force "$DR"
DR2=$S/wt-dup-moved/dup
git -C "$P" worktree add -q "$DR2" dup-b
st "$DR2" --session db-4
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/dup-2, same branch)" ]; then
  ok "matches dup-2 by branch from a new worktree path"
else bad "branch-only dup-2 rc=$rc $out $err"; fi

(cd /tmp && "$BIN/ctx-archive" -w repo dup --abandoned >/dev/null 2>&1)
st "$DR2" --session db-5
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose how to handle existing context (repo/dup-2, same branch)" ] \
   && grep -qxF "  3. Keep the existing context and start fresh (dup): $B/ctx-start --session db-5 --existing keep" <<<"$out"; then
  ok "matches dup-2 even after base dup is archived and offers dup as free name"
else bad "dup-2 without base rc=$rc $out $err"; fi

# Dir-mode topic named <base>-2 is never matched as a worktree context
git -C "$P" worktree add -q -b topwt-b "$S/wt-top/topwt" main
(cd "$P" && "$BIN/ctx-init" --on --topic topwt-2 >/dev/null 2>&1)
st "$S/wt-top/topwt" --session tw-1
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/topwt" ] \
   && [ "$(bnd "$S/wt-top/topwt")" = "$W/topwt" ]; then
  ok "dir-mode topic named <base>-2 is ignored by worktree matching"
else bad "topic -2 rc=$rc $out $err"; fi

# Moving the data repo relinks a broken <name>-N binding to <name>-N, never silently back to <name>
MV=$S/mvtest
mkdir -p "$MV/code" "$MV/data"
cp -R "$(dirname "$B")/bin" "$MV/code/bin"
cp -R "$(dirname "$B")/_template_workspace" "$MV/code/_template_workspace"
cp -R "$(dirname "$B")/_template_branch_lite" "$MV/code/_template_branch_lite"
cp -R "$(dirname "$B")/.githooks" "$MV/code/.githooks"
git init -q -b main "$MV/data" && git -C "$MV/data" commit -q --allow-empty -m seed
ln -s "$MV/data" "$MV/code/.context"
MVA=$S/mva/mvf
MVB=$S/mvb/mvf
git -C "$P" worktree add -q -b mvf-a "$MVA" main
(cd "$MVA" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-start" --session ma-1 >/dev/null 2>&1)
git -C "$P" worktree remove --force "$MVA"
git -C "$P" worktree add -q -b mvf-b "$MVB" main
(cd "$MVB" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-start" --session mb-1 --existing keep >/dev/null 2>&1)
printf 'MV-B note\n' >> "$MV/data/workspaces/repo/mvf-2/TODO.md"
(cd "$MVB" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-save" "mv note" >/dev/null 2>&1)
mv "$MV/data" "$MV/data-moved"
ln -sfn "$MV/data-moved" "$MV/code/.context"
out=$(cd "$MVB" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-init" --existing keep 2>&1); rcmk=$?
if [ $rcmk -ne 0 ] && grep -q -- '--existing is only used when' <<<"$out" \
   && [ "$(bnd "$MVB")" = "$MV/data/workspaces/repo/mvf-2" ]; then
  ok "rejects --existing keep on broken mvf-2 binding without relinking"
else bad "broken --existing keep rc=$rcmk binding=[$(bnd "$MVB")] $out"; fi
(cd "$MVB" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-start" --session mb-2 >"$S/mv.out" 2>"$S/mv.err"); rcm=$?
if [ $rcm -eq 0 ] && [ "$(bnd "$MVB")" = "$MV/data-moved/workspaces/repo/mvf-2" ] \
   && grep -qF 'MV-B note' "$MV/data-moved/workspaces/repo/mvf-2/TODO.md" \
   && [ "$(fm "$MV/data-moved/workspaces/repo/mvf-2/HANDOFF.md" branch)" = mvf-b ] \
   && [ "$(fm "$MV/data-moved/workspaces/repo/mvf/HANDOFF.md" branch)" = mvf-a ]; then
  ok "moving data repo relinks broken mvf-2 binding to moved mvf-2"
else bad "moved data repo rc=$rcm binding=[$(bnd "$MVB")] $(cat "$S/mv.out" "$S/mv.err")"; fi

# Broken <name>-N binding whose target no longer exists stops instead of redirecting to <name> or recreating empty
rm -rf "$MV/data-moved/workspaces/repo/mvf-2"
(cd "$MVB" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-start" --session mb-3 >"$S/mv2.out" 2>"$S/mv2.err"); rcm2=$?
if [ $rcm2 -ne 0 ] && [ "$(bnd "$MVB")" = "$MV/data-moved/workspaces/repo/mvf-2" ] \
   && [ ! -e "$MV/data-moved/workspaces/repo/mvf-2" ] \
   && grep -q 'broken binding' "$S/mv2.out"; then
  ok "broken mvf-2 binding with missing target stops without redirecting to mvf"
else bad "missing target rc=$rcm2 binding=[$(bnd "$MVB")] $(cat "$S/mv2.out" "$S/mv2.err")"; fi

# Broken <name>-N binding pointing to another workspace stops on both ctx-start and ctx-status
python3 "$BIN/_ctx_links.py" set "$MVB" worktree other-ws "$S/gone/other-ws/mvf-2"
(cd "$MVB" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-start" --session mb-4 >"$S/mv3.out" 2>"$S/mv3.err"); rcm3=$?
(cd "$MVB" && env -u Z_AGENT_CONTEXT "$MV/code/bin/ctx-status" >"$S/mv4.out" 2>"$S/mv4.err"); rcm4=$?
if [ $rcm3 -ne 0 ] && [ $rcm4 -ne 0 ] && [ "$(bnd "$MVB")" = "$S/gone/other-ws/mvf-2" ] \
   && grep -q 'does not match workspace' "$S/mv3.out" && grep -q 'does not match workspace' "$S/mv4.err"; then
  ok "broken mvf-2 binding to another workspace stops on ctx-start and ctx-status"
else bad "wrong ws rc=$rcm3/$rcm4 binding=[$(bnd "$MVB")] $(cat "$S/mv3.out" "$S/mv3.err" "$S/mv4.out" "$S/mv4.err")"; fi

# Interrupted --existing keep (<name>-N) between mv/bind or bind/commit resumes cleanly without repeating B5
KK=$S/kkeep
mkdir -p "$KK/code" "$KK/data" "$KK/shim"
cp -R "$(dirname "$B")/bin" "$(dirname "$B")/_template_workspace" "$(dirname "$B")/_template_branch_lite" \
  "$(dirname "$B")/.githooks" "$KK/code/"
git init -q -b main "$KK/data" && git -C "$KK/data" commit -q --allow-empty -m seed
ln -s "$KK/data" "$KK/code/.context"
mv "$KK/code/.githooks/pre-commit" "$KK/code/.githooks/pre-commit.real"
cat >"$KK/code/.githooks/pre-commit" <<EOF
#!/bin/sh
if [ -f "$KK/kill.commit" ]; then rm -f "$KK/kill.commit"; kill -TERM 0; fi
exec "\$(dirname "\$0")/pre-commit.real" "\$@"
EOF
REAL_PY=$(python3 -c 'import sys; print(sys.executable)')
cat >"$KK/shim/python3" <<EOF
#!/bin/sh
case "\$*" in *"/_ctx_links.py set "*)
  if [ -f "$KK/kill.ln" ]; then
    read -r sig when <"$KK/kill.ln"; rm -f "$KK/kill.ln"
    [ "\$when" = before ] || "$REAL_PY" "\$@"
    kill -"\$sig" 0
  fi ;;
esac
exec "$REAL_PY" "\$@"
EOF
chmod +x "$KK/code/.githooks/pre-commit" "$KK/shim/python3"
kk_start() {
  local d=$1
  shift
  (cd "$d" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY "$KK/code/bin/ctx-start" "$@" >"$S/kk.out" 2>"$S/kk.err")
  kkrc=$?
  kkout=$(cat "$S/kk.out")
}
kk_kill() {
  local d=$1 when=$2
  shift 2
  if [ "$when" = commit ]; then : >"$KK/kill.commit"; else printf 'TERM %s\n' "$when" >"$KK/kill.ln"; fi
  (cd "$d" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY CTX_INIT_KILL_BIND="$KK/kill.ln" PATH="$KK/shim:$PATH" \
    "$REAL_PY" -c 'import subprocess, sys; p = subprocess.Popen(sys.argv[1:], start_new_session=True); sys.exit(p.wait())' \
    "$KK/code/bin/ctx-start" "$@" >/dev/null 2>&1)
  krc=$?
}
KW=$KK/data/workspaces/repo
K1=$S/kk1/kp; K2=$S/kk2/kp; K3=$S/kk3/kp
git -C "$P" worktree add -q -b kp-1 "$K1" main
kk_start "$K1" --session kk-1
git -C "$KK/data" add -A && git -C "$KK/data" commit -q -m kk1

# Create kp-2 and kp-3 for K2, then archive kp-2 so --existing keep allocates kp-2 (lower than kp-3)
git -C "$P" worktree add -q -b kp-2 "$K2" main
kk_start "$K2" --session kk-2 --existing keep
unbnd "$K2"
kk_start "$K2" --session kk-3 --existing keep
git -C "$KK/data" add -A && git -C "$KK/data" commit -q -m kk23
(cd /tmp && env -u Z_AGENT_CONTEXT "$KK/code/bin/ctx-archive" -w repo kp-2 --abandoned >/dev/null 2>&1)
unbnd "$K2"

# Killed between mv and bind even with kp-3 present for the same checkout
kk_kill "$K2" before --session kk-4 --existing keep
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$KK/kill.ln" ] && [ -z "$(bnd "$K2")" ] \
  && [ -f "$KK/data/.git/ctx-pending/repo/kp-2" ] && pre_ok=1
# Another unbound checkout must not steal K2's pending kp-2
git -C "$P" worktree add -q -b kp-3 "$K3" main
kk_start "$K3" --session kk-other
other_ok=0
[ $kkrc -eq 0 ] && [ "$(first "$kkout")" = "ctx-start: choose how to handle existing context (repo/kp, different branch)" ] \
  && grep -qF '(kp-4)' <<<"$kkout" && [ -z "$(bnd "$K3")" ] \
  && [ -f "$KK/data/.git/ctx-pending/repo/kp-2" ] && other_ok=1
kk_start "$K2" --session kk-4
st_k2=$(git -C "$KK/data" status --porcelain -- workspaces/repo/kp-2 | grep -vxF " M workspaces/repo/kp-2/HANDOFF.md" || true)
if [ $pre_ok -eq 1 ] && [ $other_ok -eq 1 ] && [ $kkrc -eq 0 ] \
   && [ "$(first "$kkout")" = "ctx-start: repo/kp-2" ] \
   && grep -qxF "ctx-init: $KW/kp-2 (finishing an interrupted bootstrap)" <<<"$kkout" \
   && [ "$(bnd "$K2")" = "$KW/kp-2" ] \
   && [ ! -e "$KK/data/.git/ctx-pending/repo/kp-2" ] && [ -z "$st_k2" ]; then
  ok "--existing keep killed before bind resumes kp-2 via ctx-start without B5 or cross-checkout theft"
else bad "keep before bind pre=$pre_ok other=$other_ok rc=$kkrc st=[$st_k2] out=[$(head -5 <<<"$kkout")]"; fi

# Retrying ctx-start --existing keep after kill before bind finishes kp-4
git -C "$KK/data" add -A && git -C "$KK/data" commit -q -m kk-resumed
kk_kill "$K3" before --session kk-5 --existing keep
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$KK/kill.ln" ] && [ -z "$(bnd "$K3")" ] \
  && [ -f "$KK/data/.git/ctx-pending/repo/kp-4" ] && pre_ok=1
kk_start "$K3" --session kk-5 --existing keep
st_k4=$(git -C "$KK/data" status --porcelain -- workspaces/repo/kp-4 | grep -vxF " M workspaces/repo/kp-4/HANDOFF.md" || true)
if [ $pre_ok -eq 1 ] && [ $kkrc -eq 0 ] && [ "$(first "$kkout")" = "ctx-start: repo/kp-4" ] \
   && [ "$(bnd "$K3")" = "$KW/kp-4" ] && [ ! -e "$KW/kp-5" ] \
   && [ ! -e "$KK/data/.git/ctx-pending/repo/kp-4" ] && [ -z "$st_k4" ]; then
  ok "retrying ctx-start --existing keep after kill before bind finishes kp-4 cleanly"
else bad "keep retry before bind pre=$pre_ok rc=$kkrc st=[$st_k4] out=[$(head -5 <<<"$kkout")]"; fi

# Killed during commit after bind, then retried with --existing keep
K4=$S/kk4/kp
git -C "$P" worktree add -q -b kp-4b "$K4" main
kk_kill "$K4" commit --session kk-6 --existing keep
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$KK/kill.commit" ] && [ "$(bnd "$K4")" = "$KW/kp-5" ] \
  && git -C "$KK/data" status --porcelain -- workspaces/repo/kp-5 | grep -q '^A' && pre_ok=1
kk_start "$K4" --session kk-6 --existing keep
st_k5=$(git -C "$KK/data" status --porcelain -- workspaces/repo/kp-5 | grep -vxF " M workspaces/repo/kp-5/HANDOFF.md" || true)
if [ $pre_ok -eq 1 ] && [ $kkrc -eq 0 ] && [ "$(first "$kkout")" = "ctx-start: repo/kp-5" ] \
   && [ "$(bnd "$K4")" = "$KW/kp-5" ] && [ ! -e "$KW/kp-6" ] \
   && [ ! -e "$KK/data/.git/ctx-pending/repo/kp-5" ] && [ -z "$st_k5" ]; then
  ok "--existing keep killed during commit finishes cleanly on retry with --existing keep"
else bad "keep kill commit pre=$pre_ok rc=$kkrc st=[$st_k5] out=[$(head -5 <<<"$kkout")]"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
