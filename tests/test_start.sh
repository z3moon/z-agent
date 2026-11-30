#!/usr/bin/env bash
# Test ctx-start and ctx-session in worktrees (idempotent IDs, output budget, spill files).
#
# Usage  tests/test_start.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
export HOME=$S
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
CANARY="canary-5b1e"

AG="$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md"
mkdir -p "$(dirname "$AG")" "$Z_AGENT_STRATEGY"
printf '# demo\n\n- %s\n' "$CANARY" > "$AG"
cp "$AG" "$S/ag.orig"
printf '{"path": "~/repo", "main_branch": "main"}\n' > "$(dirname "$AG")/workspace.json"
printf '# s\n' > "$Z_AGENT_STRATEGY/STRATEGY.md"
printf '# p\n' > "$Z_AGENT_STRATEGY/principles.md"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m seed

git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init
WT="$S/wt/wt-a"
git -C "$S/repo" worktree add -q -b wt-a "$WT" main
H="$Z_AGENT_CONTEXT/workspaces/repo/wt-a/HANDOFF.md"
spill_file() {
  python3 - "$HOME/.local/state/z-agent/spill" "$1" "$2" "$3" <<'PY'
import hashlib, os, re, sys
d, name, kind, sid = sys.argv[1:5]
p = re.sub(r"[^A-Za-z0-9._-]", "_", name).lstrip(".")[:71] or "ctx"
h = hashlib.sha256(name.encode("utf-8")).hexdigest()[:8]
s = ("-" + re.sub(r"[^A-Za-z0-9._-]", "_", sid).lstrip(".")[:80]) if sid else ""
print(os.path.join(d, "ctx-start-%s-%s-%s%s.txt" % (p, h, kind, s)))
PY
}
WS_FILE="$(spill_file repo/wt-a workspace s-1)"

footer_bytes() { sed -n 's/^--- ctx-start output \([0-9]*\) bytes.*/\1/p' "$1"; }
sessions_of() {
  awk 'NR > 1 && /^---$/ { exit } /^sessions:/ { on = 1; print; next } on && /^ *- / { print; next } { on = 0 }' "$1"
}
rest_of() {
  python3 - "$1" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
sys.stdout.write(re.sub(r"^sessions:.*\n( *- .*\n)*", "", s, count=1, flags=re.M))
PY
}
set_sessions() {
  python3 - "$S/h.orig" "$H" "$1" <<'PY'
import re, sys
src, dst, repl = sys.argv[1:4]
s = open(src).read()
s = re.sub(r"^sessions:.*\n( *- .*\n)*", repl + "\n" if repl else "", s, count=1, flags=re.M)
open(dst, "w").write(s)
PY
}

# Skip on main checkout
out=$(cd "$S/repo" && "$BIN/ctx-start" --session x 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && [ "$(head -1 <<<"$out")" = "ctx-start: skip (not a linked worktree) $S/repo" ] \
   && ! grep -q '^Status line: ' <<<"$out" \
   && [ ! -e "$S/repo/.agent-context" ]; then
  ok "main checkout skips"; else bad "skip rc=$rc $out"; fi

# First session
CTXD="$Z_AGENT_CONTEXT/workspaces/repo/wt-a"
(cd "$WT" && "$BIN/ctx-start" --session s-1 >"$S/out1" 2>"$S/err1"); rc=$?
if [ $rc -eq 0 ] && [ "$(python3 "$BIN/_ctx_links.py" get "$WT" worktree)" = "$CTXD" ] && [ ! -e "$WT/.agent-context" ] && grep -q '^ctx-init: ' "$S/out1" \
   && grep -q '^ctx-session: s-1 added$' "$S/out1" && grep -q "$CANARY" "$S/out1" \
   && grep -qxF 'Status line: z-agent: on repo/wt-a (supersedes any earlier [z-agent turn] line for this turn)' "$S/out1" \
   && grep -q '^--- promotion triggers ---$' "$S/out1"; then
  ok "first session runs init, session, workspace, and status"; else bad "first session rc=$rc $(cat "$S/out1" "$S/err1")"; fi

if grep -qF "1. $CTXD/HANDOFF.md (" "$S/out1" \
   && grep -qF "$Z_AGENT_STRATEGY/STRATEGY.md, $Z_AGENT_STRATEGY/principles.md" "$S/out1"; then
  ok "files to read lists HANDOFF first and includes strategy files"; else bad "files to read $(cat "$S/out1")"; fi

# Strategy Files to read variants (core principles fallback, principles.local.md, custom override, missing STRATEGY.md)
CODE_DIR="$(cd "$BIN/.." && pwd -P)"
mv "$Z_AGENT_STRATEGY/principles.md" "$S/principles.orig"
out_core=$(cd "$WT" && "$BIN/ctx-start" --session s-1 2>/dev/null); rc_core=$?
printf '# local\n' > "$Z_AGENT_STRATEGY/principles.local.md"
out_loc=$(cd "$WT" && "$BIN/ctx-start" --session s-1 2>/dev/null); rc_loc=$?
cp "$S/principles.orig" "$Z_AGENT_STRATEGY/principles.md"
out_cust=$(cd "$WT" && "$BIN/ctx-start" --session s-1 2>/dev/null); rc_cust=$?
mkdir -p "$S/empty-strat"
out_nostr=$(cd "$WT" && Z_AGENT_STRATEGY=$S/no-strat "$BIN/ctx-start" --session s-1 2>/dev/null); rc_nostr=$?
out_empstr=$(cd "$WT" && Z_AGENT_STRATEGY=$S/empty-strat "$BIN/ctx-start" --session s-1 2>/dev/null); rc_empstr=$?
rm -f "$Z_AGENT_STRATEGY/principles.local.md"
if [ $rc_core -eq 0 ] && grep -qF "2. $Z_AGENT_STRATEGY/STRATEGY.md, $CODE_DIR/_template_strategy/principles.md (" <<<"$out_core" \
   && ! grep -qF 'principles.local.md' <<<"$out_core" \
   && [ $rc_loc -eq 0 ] && grep -qF "2. $Z_AGENT_STRATEGY/STRATEGY.md, $CODE_DIR/_template_strategy/principles.md, $Z_AGENT_STRATEGY/principles.local.md (" <<<"$out_loc" \
   && [ $rc_cust -eq 0 ] && grep -qF "2. $Z_AGENT_STRATEGY/STRATEGY.md, $Z_AGENT_STRATEGY/principles.md, $Z_AGENT_STRATEGY/principles.local.md (" <<<"$out_cust" \
   && ! grep -qF '_template_strategy/principles.md' <<<"$out_cust" \
   && grep -qF "3. $CODE_DIR/rules/attached/agent_context.md (agent-context protocol, applies for the rest of the session; skip if already read in this session)" <<<"$out_core" \
   && [ $rc_nostr -eq 0 ] && grep -qxF "2. $CODE_DIR/rules/attached/agent_context.md (agent-context protocol, applies for the rest of the session; skip if already read in this session)" <<<"$out_nostr" \
   && ! grep -qF '3. ' <<<"$out_nostr" && ! grep -qF '_template_strategy/principles.md' <<<"$out_nostr" \
   && [ $rc_empstr -eq 0 ] && ! grep -qF '3. ' <<<"$out_empstr"; then
  ok "files to read falls back to core principles, appends principles.local.md, and skips uninitialized strategy"
else
  bad "strategy files to read rc=$rc_core/$rc_loc/$rc_cust/$rc_nostr/$rc_empstr core=[$out_core] loc=[$out_loc] cust=[$out_cust]"
fi

n=$(footer_bytes "$S/out1"); real=$(wc -c <"$S/out1" | tr -d ' ')
if [ -n "$n" ] && [ "$n" = "$real" ]; then
  ok "footer byte count matches actual output ($real)"; else bad "byte count shown=[$n] real=$real"; fi

# Repeat with same session ID
(cd "$WT" && "$BIN/ctx-start" --session s-1 >"$S/out2" 2>&1); rc=$?
got=$(sessions_of "$H")
if [ $rc -eq 0 ] && [ "$got" = $'sessions:\n  - s-1' ] && grep -q '^ctx-session: s-1 already present$' "$S/out2" \
   && ! grep -q '^ctx-init: ' "$S/out2"; then
  ok "repeat run keeps single session entry"; else bad "repeat run rc=$rc [$got] $(cat "$S/out2")"; fi

# Worktrees ignore differing session env vars
(cd "$WT" && env -u ANTIGRAVITY_CONVERSATION_ID -u CODEX_THREAD_ID -u CLAUDE_CODE_SESSION_ID "$BIN/ctx-start" --session s-1 >"$S/out8a" 2>/dev/null); rca=$?
(cd "$WT" && ANTIGRAVITY_CONVERSATION_ID=other-1 CODEX_THREAD_ID=other-2 "$BIN/ctx-start" --session s-1 >"$S/out8b" 2>/dev/null); rcb=$?
if [ $rca -eq 0 ] && [ $rcb -eq 0 ] && cmp -s "$S/out8a" "$S/out8b" && [ "$(sessions_of "$H")" = $'sessions:\n  - s-1' ]; then
  ok "worktree ignores conflicting session env vars"; else bad "relay rc=$rca/$rcb $(diff "$S/out8a" "$S/out8b")"; fi

# ctx-session formats
cp "$H" "$S/h.orig"
set_sessions 'sessions: [a, b]'
out=$(cd "$WT" && "$BIN/ctx-session" c 2>&1); rc=$?
got=$(sessions_of "$H")
if [ $rc -eq 0 ] && [ "$got" = $'sessions:\n  - a\n  - b\n  - c' ] && [ "$(rest_of "$H")" = "$(rest_of "$S/h.orig")" ]; then
  ok "converts inline list to block without altering other lines"; else bad "inline rc=$rc [$got] $out"; fi

out=$(cd "$WT" && "$BIN/ctx-status" 2>&1)
if grep -q '^\[x\] sessions >= 3 *: 3$' <<<"$out"; then
  ok "ctx-status counts updated sessions accurately"; else bad "ctx-status sessions $out"; fi

set_sessions $'sessions:\n- a'
(cd "$WT" && "$BIN/ctx-session" b >/dev/null 2>&1)
got=$(sessions_of "$H")
if [ "$got" = $'sessions:\n- a\n- b' ]; then
  ok "matches existing block indentation"; else bad "indent [$got]"; fi

set_sessions 'sessions:'
today=$(date +%F)
(cd "$WT" && "$BIN/ctx-session" >/dev/null 2>&1 && "$BIN/ctx-session" >/dev/null 2>&1)
got=$(sessions_of "$H")
if [ "$got" = "sessions:"$'\n'"  - $today-1"$'\n'"  - $today-2" ]; then
  ok "generates YYYY-MM-DD-N when no ID is given"; else bad "date ID [$got]"; fi

cp "$H" "$S/h.before"
out=$(cd "$WT" && "$BIN/ctx-session" 'a b' 2>&1); rc=$?
if [ $rc -ne 0 ] && cmp -s "$H" "$S/h.before"; then
  ok "rejects malformed session ID without touching HANDOFF"; else bad "bad ID rc=$rc $out"; fi

set_sessions ''
out=$(cd "$WT" && "$BIN/ctx-session" z 2>&1); rc=$?
got=$(sessions_of "$H")
if [ $rc -eq 0 ] && [ "$got" = $'sessions:\n  - z' ] && [ "$(rest_of "$H")" = "$(rest_of "$S/h.orig")" ]; then
  ok "adds sessions key at end of frontmatter when missing"; else bad "missing key rc=$rc [$got] $out"; fi
cp "$S/h.orig" "$H"

# Output budget
{ printf '# demo\n\n'; for i in $(seq 1 300); do printf -- '- %s line %03d padding padding padding\n' "$CANARY" "$i"; done; } > "$AG"
(cd "$WT" && "$BIN/ctx-start" --session s-1 >"$S/out3" 2>/dev/null); rc=$?
bytes=$(wc -c <"$S/out3" | tr -d ' '); lines=$(wc -l <"$S/out3" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$bytes" -le 9000 ] && [ "$lines" -le 240 ] && grep -qF "$WS_FILE" "$S/out3" \
   && ! grep -q 'line 150' "$S/out3" && grep -q '^--- promotion triggers ---$' "$S/out3" \
   && [ "$(cat "$WS_FILE")" = "$(cd "$WT" && "$BIN/ctx-workspace" 2>&1)" ]; then
  ok "spills oversized workspace output to file within budget ($bytes bytes, $lines lines)"
else bad "byte budget rc=$rc bytes=$bytes lines=$lines $(head -20 "$S/out3")"; fi

{ printf '# demo\n\n'; for i in $(seq 1 260); do printf -- '- %d\n' "$i"; done; } > "$AG"
(cd "$WT" && "$BIN/ctx-start" --session s-1 >"$S/out4" 2>/dev/null); rc=$?
lines=$(wc -l <"$S/out4" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$lines" -le 240 ] && grep -qF "$WS_FILE" "$S/out4"; then
  ok "enforces line budget ($lines lines)"; else bad "line budget rc=$rc lines=$lines"; fi

cp "$S/ag.orig" "$AG"
(cd "$WT" && "$BIN/ctx-start" --session s-1 >"$S/out5" 2>/dev/null)
if [ ! -e "$WS_FILE" ] && grep -q "$CANARY" "$S/out5" && ! grep -qF "$WS_FILE" "$S/out5"; then
  ok "removes spill file once output fits inline again"; else bad "restore inline $(cat "$S/out5")"; fi

# Binding pointing elsewhere
mkdir -p "$S/elsewhere"; python3 "$BIN/_ctx_links.py" set "$WT" worktree repo "$S/elsewhere"
{ printf '# demo\n\n'; for i in $(seq 1 300); do printf -- '- %s line %03d padding padding padding\n' "$CANARY" "$i"; done; } > "$AG"
(cd "$WT" && "$BIN/ctx-start" --session s-1 >"$S/out6" 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && [ -f "$WS_FILE" ] && [ -z "$(ls -A "$S/elsewhere")" ] \
   && grep -qF "1. $CTXD/HANDOFF.md (" "$S/out6" && grep -q '^⚠ .*points to' "$S/out6" \
   && [ "$(python3 "$BIN/_ctx_links.py" get "$WT" worktree)" = "$S/elsewhere" ]; then
  ok "warns on mismatched binding and writes to resolved context"; else bad "mismatched link rc=$rc $(head -12 "$S/out6")"; fi
python3 "$BIN/_ctx_links.py" set "$WT" worktree repo "$CTXD"
cp "$S/ag.orig" "$AG"

# Missing HANDOFF
mv "$H" "$S/h.moved"
(cd "$WT" && "$BIN/ctx-start" --session s-1 >"$S/out7" 2>"$S/err7"); rc=$?
if [ $rc -ne 0 ] && grep -qF "1. $CTXD/HANDOFF.md (missing)" "$S/out7" \
   && grep -q 'HANDOFF not found' "$S/out7" && ! grep -q '^Status line: ' "$S/out7" && ! grep -q Traceback "$S/err7"; then
  ok "missing HANDOFF surfaces subscript error and exits non-zero"; else bad "missing HANDOFF rc=$rc $(cat "$S/out7" "$S/err7")"; fi
mv "$S/h.moved" "$H"

# Failed ctx-session with existing HANDOFF omits Status line
out_bad=$(cd "$WT" && "$BIN/ctx-start" --session 'a b' 2>/dev/null); rc_bad=$?
if [ $rc_bad -ne 0 ] && grep -q 'ctx-session: ID must use' <<<"$out_bad" && ! grep -q '^Status line: ' <<<"$out_bad"; then
  ok "failed ctx-session with existing HANDOFF omits Status line"; else bad "bad session status line rc=$rc_bad [$out_bad]"; fi

# New repo attaches automatically when main branch is detectable
git init -q -b main "$S/repo2" && git -C "$S/repo2" commit -q --allow-empty -m init
git -C "$S/repo2" worktree add -q -b wt-b "$S/wt/wt-b" main
out=$(cd "$S/wt/wt-b" && "$BIN/ctx-start" --session x 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(python3 "$BIN/_ctx_links.py" get "$S/wt/wt-b" worktree)" = "$Z_AGENT_CONTEXT/workspaces/repo2/wt-b" ] \
   && grep -qF '"path": "~/repo2"' "$Z_AGENT_CONTEXT/workspaces/repo2/workspace.json"; then
  ok "new repo worktree attaches automatically"; else bad "new repo rc=$rc $out"; fi

# Undetectable main branch stops and instructs rerun
git init -q -b trunk "$S/repo3" && git -C "$S/repo3" commit -q --allow-empty -m init
git -C "$S/repo3" worktree add -q -b wt-c "$S/wt/wt-c" trunk
out=$(cd "$S/wt/wt-c" && "$BIN/ctx-start" --session x 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q -- '--main-branch' <<<"$out" && grep -q 'run ctx-start again' <<<"$out" \
   && [ -z "$(python3 "$BIN/_ctx_links.py" get "$S/wt/wt-c" worktree)" ] && [ ! -e "$Z_AGENT_CONTEXT/workspaces/repo3" ]; then
  ok "stops with instructions when main branch cannot be detected"; else bad "main branch rc=$rc $out"; fi

# Dubious ownership
git -C "$S/repo" worktree add -q -b wt-dub "$S/wt/wt-dub" main
mkdir -p "$WT/sub"
out_new=$(cd "$S/wt/wt-dub" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$BIN/ctx-start" --session s-dub 2>&1); rc_new=$?
out_root=$(cd "$WT" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$BIN/ctx-start" --session s-dub 2>&1); rc_root=$?
out_sub=$(cd "$WT/sub" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$BIN/ctx-start" --session s-dub 2>&1); rc_sub=$?
out_st=$(cd "$WT" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$BIN/ctx-status" 2>&1); rc_st=$?
out_in=$(cd "$S/wt/wt-dub" && GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$BIN/ctx-init" 2>&1); rc_in=$?
if [ $rc_new -eq 0 ] && grep -q '^ctx-start: warning (.*dubious ownership' <<<"$out_new" && grep -q 'safe.directory' <<<"$out_new" \
   && [ $rc_root -eq 0 ] && grep -q '^ctx-start: warning (.*dubious ownership' <<<"$out_root" && ! grep -q 'does not point to' <<<"$out_root" \
   && [ $rc_sub -eq 0 ] && grep -q '^ctx-start: warning (.*dubious ownership' <<<"$out_sub" \
   && [ $rc_st -ne 0 ] && grep -q 'dubious ownership' <<<"$out_st" \
   && [ $rc_in -ne 0 ] && grep -q 'dubious ownership' <<<"$out_in"; then
  ok "dubious ownership warns in ctx-start (new/root/subdir) and errors clearly in ctx-status/ctx-init"
else
  bad "dubious ownership rc=$rc_new/$rc_root/$rc_sub/$rc_st/$rc_in new=[$out_new] root=[$out_root] sub=[$out_sub] st=[$out_st] in=[$out_in]"
fi

# ctx-session commits only session-line changes and keeps the newest 5 IDs.
WTS="$S/wt/wt-s"
git -C "$S/repo" worktree add -q -b wt-s "$WTS" main
(cd "$WTS" && "$BIN/ctx-init" >/dev/null 2>&1)
HS="$Z_AGENT_CONTEXT/workspaces/repo/wt-s/HANDOFF.md"
s_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/wt-s; }
s_head() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
s_ids() { sessions_of "$HS" | sed -n 's/^ *- //p' | tr '\n' ' '; }
sess() { (cd "$WTS" && "$BIN/ctx-session" "$@" 2>/dev/null); }
upd=$(sed -n 's/^updated: //p' "$HS")
out=$(sess c1); rc=$?
head1=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
out2=$(sess c1); rc2=$?
if [ $rc -eq 0 ] && [ "$out" = "ctx-session: c1 added" ] && [ -z "$(s_status)" ] && [ "$(s_head)" = "repo/wt-s: session c1" ] \
   && [ "$(sed -n 's/^updated: //p' "$HS")" = "$upd" ] && [ $rc2 -eq 0 ] && [ "$out2" = "ctx-session: c1 already present" ] \
   && [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" = "$head1" ]; then
  ok "ctx-session commits a new ID without stamping updated: and skips the commit when already present"
else bad "session commit rc=$rc/$rc2 out=[$out][$out2] st=[$(s_status)] head=$(s_head)"; fi

for i in 2 3 4 5 6 7; do sess "c$i" >/dev/null; done
if [ "$(s_ids)" = "c3 c4 c5 c6 c7 " ] && [ -z "$(s_status)" ] && [ "$(s_head)" = "repo/wt-s: session c7" ]; then
  ok "sessions keeps the newest 5 IDs and commits each trim"
else bad "session cap ids=[$(s_ids)] st=[$(s_status)] head=$(s_head)"; fi

python3 - "$HS" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
open(sys.argv[1], "w").write(re.sub(r"^sessions:\n( *- .*\n)*", "sessions: [a, b, c, d, e, f]\n", s, count=1, flags=re.M))
PY
git -C "$Z_AGENT_CONTEXT" commit -q -m inline -- "$HS"
out=$(sess g); rc=$?
if [ $rc -eq 0 ] && [ "$(sessions_of "$HS" | tr '\n' '|')" = "sessions:|  - c|  - d|  - e|  - f|  - g|" ] && [ -z "$(s_status)" ]; then
  ok "an inline list over the cap becomes a block list of the newest 5"
else bad "inline cap rc=$rc out=[$out] sessions=[$(sessions_of "$HS")] st=[$(s_status)]"; fi

printf 'unsaved body edit\n' >> "$HS"
head1=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
out=$(sess d1); rc=$?
if [ $rc -eq 0 ] && [ "$out" = "ctx-session: d1 added" ] && [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" = "$head1" ] \
   && [ "$(s_status)" = " M workspaces/repo/wt-s/HANDOFF.md" ] && grep -qx '  - d1' "$HS" && grep -qx 'unsaved body edit' "$HS"; then
  ok "ctx-session leaves HANDOFF uncommitted when it has unsaved body edits"
else bad "dirty body rc=$rc out=[$out] st=[$(s_status)]"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- "$HS"

out=$(cd "$WTS" && CTX_SESSION_DETACH=1 "$BIN/ctx-start" --session bg1 2>/dev/null); rc=$?
for _ in $(seq 100); do [ "$(s_head)" = "repo/wt-s: session bg1" ] && [ -z "$(s_status)" ] && break; sleep 0.1; done
if [ $rc -eq 0 ] && grep -qx 'ctx-session: bg1 added' <<<"$out" && [ "$(s_head)" = "repo/wt-s: session bg1" ] && [ -z "$(s_status)" ]; then
  ok "ctx-start commits the session line in the background"
else bad "background commit rc=$rc head=$(s_head) st=[$(s_status)] $out"; fi

sed 's/^status: active$/status: paused/' "$HS" > "$S/hs.edit" && cat "$S/hs.edit" > "$HS"
head1=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
out=$(sess d2); rc=$?
if [ $rc -eq 0 ] && [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" = "$head1" ] && grep -qx 'status: paused' "$HS" \
   && [ "$(s_status)" = " M workspaces/repo/wt-s/HANDOFF.md" ]; then
  ok "ctx-session leaves HANDOFF uncommitted when another frontmatter key has unsaved edits"
else bad "dirty frontmatter rc=$rc out=[$out] st=[$(s_status)]"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- "$HS"

out=$(cd "$WTS" && env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME -u GIT_COMMITTER_EMAIL \
  GIT_CONFIG_NOSYSTEM=1 EMAIL= "$BIN/ctx-session" e1 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qx 'ctx-session: e1 added' <<<"$out" && grep -q '^ctx-session: warning: HANDOFF was not committed' <<<"$out" \
   && grep -qx '  - e1' "$HS" && [ "$(s_status)" = " M workspaces/repo/wt-s/HANDOFF.md" ]; then
  ok "a failed session commit warns without failing ctx-session"
else bad "commit failure rc=$rc out=[$out] st=[$(s_status)]"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
