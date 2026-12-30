#!/usr/bin/env bash
# Test ctx-hook SessionStart integration for Antigravity, Claude, and Codex.
# Verifies injection, skip/subagent/bad-input/failure/timeout handling, pre-check, and bounded logging.
#
# Usage  tests/test_hook.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
SRC="$(cd "$BIN/.." && pwd -P)"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY Z_AGENT_CONFIG
export HOME=$S/home
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
MARK='[z-agent hook]'

# Simulate an installed clone with .context symlink so test override notices do not enter hook output.
mkcode() {
  mkdir -p "$1"
  cp -R "$SRC/bin" "$SRC/rules" "$SRC/skills" "$SRC/.githooks" "$SRC"/_template_* "$1/"
  ln -s "$S/data" "$1/.context"
  ln -s "$S/strat" "$1/.strategy"
}
mkdir -p "$HOME" "$S/data" "$S/strat" "$S/plain"
git init -q -b main "$S/data" && git -C "$S/data" commit -q --allow-empty -m seed
C=$S/code; mkcode "$C"
LOG=$HOME/.local/state/z-agent/hook.log
git init -q -b main "$HOME/repo" && git -C "$HOME/repo" commit -q --allow-empty -m init
WT=$HOME/wt-a
git -C "$HOME/repo" worktree add -q -b wt-a "$WT" main
H=$S/data/workspaces/repo/wt-a/HANDOFF.md

hk() {
  out=$(printf '%s' "$2" | "${3:-$C/bin/ctx-hook}" "$1" 2>"$S/hook.err"); rc=$?
}
agy() { printf '{"conversationId": "%s", "workspacePaths": ["%s"]%s}' "$1" "$2" "${3-}"; }
std() { printf '{"session_id": "%s", "cwd": "%s", "hook_event_name": "SessionStart", "source": "startup"}' "$1" "$2"; }
amsg() {
  python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
assert isinstance(d, dict) and set(d) <= {"injectSteps"}
sys.stdout.write("".join(s["systemMessage"]["systemMessage"] for s in d.get("injectSteps", [])))' <<<"$1"
}
cmsg() {
  python3 -c '
import json, sys
want = sys.argv[1]
d = json.loads(sys.stdin.read())
assert isinstance(d, dict) and set(d) == {"hookSpecificOutput"}, d
h = d["hookSpecificOutput"]
assert isinstance(h, dict) and set(h) == {"hookEventName", "additionalContext"}, h
assert h["hookEventName"] == want and isinstance(h["additionalContext"], str), h
sys.stdout.write(h["additionalContext"])' "$2" <<<"$1"
}
marked() { case "$1" in "$MARK"*) return 0 ;; esac; return 1; }
lastlog() { tail -n 1 "$LOG" 2>/dev/null; }
nbytes() { printf '%s' "$1" | wc -c | tr -d ' '; }

# Skipped directories
skipped() { marked "$1" && grep -q "^ctx-start: skip (not a linked worktree) $2\$" <<<"$1"; }
good=1
for d in "$HOME/repo" "$S/plain"; do
  hk claude "$(std sid-n "$d")"; [ $rc -eq 0 ] && skipped "$out" "$d" || good=0
  hk codex "$(std sid-n "$d")"; [ $rc -eq 0 ] && skipped "$(cmsg "$out" SessionStart)" "$d" || good=0
  hk antigravity "$(agy sid-n "$d")"; [ $rc -eq 0 ] && skipped "$(amsg "$out")" "$d" || good=0
done
if [ $good -eq 1 ] && grep -q ' antigravity skip ' "$LOG" && grep -q ' codex skip ' "$LOG"; then
  ok "non-context directories inject the ctx-start skip line"; else bad "skip [$out] $(cat "$S/hook.err" "$LOG")"; fi

# Worktree injection
hk claude "$(std sid-c "$WT")"
l1=$(sed -n 1p <<<"$out"); l2=$(sed -n 2p <<<"$out")
n=$(nbytes "$out"); m=$(nbytes "$l1")
if [ $rc -eq 0 ] && marked "$out" && grep -q 'sid-c' <<<"$l1" && [ "$l2" = "ctx-start: repo/wt-a" ] \
   && grep -qx 'ctx-session: sid-c added' <<<"$out" && grep -qx '  - sid-c' "$H" \
   && [ "$n" -le $((9000 + m + 1)) ] && ! grep -q '^ctx: ' <<<"$out" && lastlog | grep -q ' claude start parent=- sid=sid-c src=startup '; then
  ok "worktree emits marker line followed by ctx-start output (${n} bytes)"; else bad "worktree claude rc=$rc $out $(cat "$S/hook.err")"; fi

hk antigravity "$(agy sid-j "$WT")"
msg=$(amsg "$out"); jrc=$?
if [ $rc -eq 0 ] && [ $jrc -eq 0 ] && marked "$msg" && grep -qx 'ctx-session: sid-j added' <<<"$msg" \
   && grep -qx '  - sid-j' "$H" && lastlog | grep -q ' antigravity start parent=no sid=sid-j '; then
  ok "Antigravity wraps output in injectSteps systemMessage"; else bad "worktree antigravity rc=$rc/$jrc $out"; fi

hk codex "$(std sid-x "$WT")"
msg=$(cmsg "$out" SessionStart); jrc=$?
if [ $rc -eq 0 ] && [ $jrc -eq 0 ] && marked "$msg" && grep -qx 'ctx-session: sid-x added' <<<"$msg" && lastlog | grep -q ' codex start '; then
  ok "Codex wraps output in hookSpecificOutput JSON"; else bad "worktree codex rc=$rc/$jrc $out"; fi

# Dir mode
N=$HOME/notes; mkdir -p "$N"
(cd "$N" && "$C/bin/ctx-init" --on --topic a >/dev/null 2>&1 && "$C/bin/ctx-init" --on --topic b >/dev/null 2>&1)
hk claude "$(std sid-d "$N")"
l2=$(sed -n 2p <<<"$out")
if [ $rc -eq 0 ] && marked "$out" && [ "${l2#ctx-start: choose a topic}" != "$l2" ] \
   && grep -qF -- '--session sid-d --topic <topic>' <<<"$out" && ! grep -rqx '  - sid-d' "$S/data/workspaces/notes"; then
  ok "multiple topics emit choose-a-topic output without binding"; else bad "dir mode choose rc=$rc $out"; fi

N1=$HOME/one; mkdir -p "$N1"
(cd "$N1" && "$C/bin/ctx-init" --on >/dev/null 2>&1)
H1=$S/data/workspaces/one/main/HANDOFF.md
hk codex "$(std sid-q "$N1")"
msg=$(cmsg "$out" SessionStart); jrc=$?
if [ $rc -eq 0 ] && [ $jrc -eq 0 ] && marked "$msg" && grep -qF -- '--session sid-q --no-topic' <<<"$msg" && ! grep -qx '  - sid-q' "$H1"; then
  ok "single topic asks instead of binding"; else bad "dir mode single rc=$rc/$jrc $out"; fi

(cd "$N1" && "$C/bin/ctx-start" --session sid-q --no-topic >/dev/null 2>&1)
hk codex "$(std sid-q "$N1")"
msg=$(cmsg "$out" SessionStart); jrc=$?
if [ $rc -eq 0 ] && [ $jrc -eq 0 ] && marked "$msg" && grep -q '^ctx-start: skip (no topic for this session)' <<<"$msg" \
   && lastlog | grep -q ' codex skip parent=- sid=sid-q '; then
  ok "session that chose no topic gets the skip line on the next start"; else bad "no-topic hook rc=$rc/$jrc $out $(lastlog)"; fi

out=$(std sid-e "$N1" | ANTIGRAVITY_CONVERSATION_ID=other "$C/bin/ctx-hook" codex 2>/dev/null); rc=$?
msg_cx=$(cmsg "$out" SessionStart 2>/dev/null); jrc_cx=$?
out_cl=$(std sid-e2 "$N1" | ANTIGRAVITY_CONVERSATION_ID=other CODEX_THREAD_ID=other2 "$C/bin/ctx-hook" claude 2>/dev/null); rc_cl=$?
out_ag=$(agy sid-e3 "$N1" | CLAUDE_CODE_SESSION_ID=other CODEX_THREAD_ID=other2 "$C/bin/ctx-hook" antigravity 2>/dev/null); rc_ag=$?
msg_ag=$(amsg "$out_ag" 2>/dev/null); jrc_ag=$?
if [ $rc -eq 0 ] && [ $jrc_cx -eq 0 ] && marked "$msg_cx" && grep -qF -- '--session sid-e --topic <topic>' <<<"$msg_cx" \
   && [ $rc_cl -eq 0 ] && marked "$out_cl" && grep -qF -- '--session sid-e2 --topic <topic>' <<<"$out_cl" \
   && [ $rc_ag -eq 0 ] && [ $jrc_ag -eq 0 ] && marked "$msg_ag" && grep -qF -- '--session sid-e3 --topic <topic>' <<<"$msg_ag"; then
  ok "hook clears foreign tools' inherited session env vars in dir mode"
else bad "foreign env rc=$rc/$jrc_cx/$rc_cl/$rc_ag/$jrc_ag out=[$out] cl=[$out_cl] ag=[$out_ag] $(lastlog)"; fi

# Subagent
before=$(cat "$H")
hk antigravity "$(agy sid-sub "$WT" ', "parentConversationId": "sid-j"')"
if [ $rc -eq 0 ] && [ "$out" = "{}" ] && [ "$(cat "$H")" = "$before" ] && lastlog | grep -q ' antigravity subagent parent=yes '; then
  ok "Antigravity subagent skips ctx-start"; else bad "subagent rc=$rc $out $(lastlog)"; fi

# Invalid stdin or missing path/session ID
good=1
for t in antigravity claude codex; do
  want=""; [ $t = antigravity ] && want="{}"
  for inp in "" "not json" "[]" '"x"' '{"cwd": 5, "session_id": 5, "conversationId": 5}' "{\"cwd\": \"$WT\"}" \
             "{\"session_id\": \"s\", \"conversationId\": \"s\", \"cwd\": \"rel\", \"workspacePaths\": [\"rel\"]}" \
             "{\"session_id\": \"a b\", \"conversationId\": \"a b\", \"cwd\": \"$WT\", \"workspacePaths\": [\"$WT\"]}"; do
    hk $t "$inp"
    [ $rc -eq 0 ] && [ "$out" = "$want" ] || { good=0; echo "  $t [$inp] rc=$rc [$out]"; }
  done
done
for inp in '{"conversationId": "s"}' '{"conversationId": "s", "workspacePaths": []}' \
           "{\"conversationId\": \"s\", \"workspacePaths\": [\"$WT\", \"$S/plain\"]}"; do
  hk antigravity "$inp"
  [ $rc -eq 0 ] && [ "$out" = "{}" ] || { good=0; echo "  antigravity [$inp] rc=$rc [$out]"; }
done
hk bogus "$(std s "$WT")"; [ $rc -eq 0 ] && [ -z "$out" ] && lastlog | grep -q ' ? error ' || good=0
if [ $good -eq 1 ] && [ "$(cat "$H")" = "$before" ] && grep -q ' badinput ' "$LOG" && grep -q ' antigravity nodir ' "$LOG"; then
  ok "invalid stdin, unknown tool, and missing path/ID exit 0 without injecting"; else bad "bad input $(tail -n 5 "$LOG")"; fi

# ctx-start failure and timeout
C2=$S/code2; mkcode "$C2"
printf '#!/bin/sh\necho "ctx-start: x"\nexit 1\n' > "$C2/bin/ctx-start"; chmod +x "$C2/bin/ctx-start"
hk claude "$(std sid-f "$WT")" "$C2/bin/ctx-hook"; r1=$rc; o1=$out
hk antigravity "$(agy sid-f "$WT")" "$C2/bin/ctx-hook"
if [ $r1 -eq 0 ] && [ -z "$o1" ] && [ $rc -eq 0 ] && [ "$out" = "{}" ] && lastlog | grep -q ' antigravity fail rc=1 '; then
  ok "failed ctx-start injects nothing"; else bad "ctx-start fail rc=$r1/$rc [$o1] [$out]"; fi

printf '#!/bin/sh\necho $$ > %s\nsleep 30\necho late > %s\n' "$S/pid" "$S/late" > "$C2/bin/ctx-start"
t0=$(date +%s)
out=$(std sid-t "$WT" | CTX_HOOK_LIMIT=1 "$C2/bin/ctx-hook" codex 2>/dev/null); rc=$?
t1=$(date +%s)
pid=$(cat "$S/pid" 2>/dev/null)
if [ $rc -eq 0 ] && [ -z "$out" ] && [ $((t1 - t0)) -le 5 ] && [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null \
   && [ ! -e "$S/late" ] && lastlog | grep -q ' codex timeout '; then
  ok "timed-out ctx-start is killed and injects nothing ($((t1 - t0))s)"; else bad "timeout rc=$rc [$out] $((t1 - t0))s pid=$pid $(lastlog)"; fi

# Pre-check
C3=$S/code3; mkcode "$C3"
printf '#!/bin/sh\ntouch %s\necho "ctx-start: skip (stub)"\n' "$S/called" > "$C3/bin/ctx-start"
git -C "$HOME/repo" worktree add -q -b w2 "$HOME/w2" main
G=$HOME/g; git init -q -b main "$G" && git -C "$G" commit -q --allow-empty -m init
mkdir -p "$G/sub" "$WT/sub" "$N1/sub"
(cd "$G" && "$C/bin/ctx-init" --on >/dev/null 2>&1)
pre() {
  rm -f "$S/called"; hk claude "$(std sid-p "$1")" "$C3/bin/ctx-hook"
  if [ -e "$S/called" ]; then echo run; else echo skip; fi
}
real() {
  case "$(cd "$1" && "$C/bin/ctx-start" --session sid-p </dev/null 2>&1 | head -1)" in
    "ctx-start: skip"*) echo skip ;;
    *) echo run ;;
  esac
}
good=1
while read -r wp wr d; do
  p=$(pre "$d"); r=$(real "$d")
  [ "$p" = "$wp" ] && [ "$r" = "$wr" ] || { good=0; echo "  $d pre=$p(want $wp) ctx-start=$r(want $wr)"; }
done <<EOF
run run $WT
run run $HOME/w2
run run $WT/sub
run run $G
run run $G/sub
run run $N1
run run $N1/sub
skip skip $S/plain
run skip $HOME/repo
EOF
rm -f "$S/called"
std sid-p "$S/plain" | GIT_DIR="$HOME/repo/.git/worktrees/wt-a" "$C3/bin/ctx-hook" claude >/dev/null 2>&1
[ -e "$S/called" ] || { good=0; echo "  skipped even with GIT_DIR set"; }
if [ $good -eq 1 ]; then
  ok "pre-check only skips locations where ctx-start also skips"; else bad "pre-check $(tail -n 3 "$LOG")"; fi

# Symlinked .git worktree and dubious ownership
WT_SYM=$HOME/wt-symgit
git -C "$HOME/repo" worktree add -q -b wt-symgit "$WT_SYM" main
rm -f "$WT_SYM/.git"
ln -s "$HOME/repo/.git/worktrees/wt-symgit" "$WT_SYM/.git"
p_sym=$(pre "$WT_SYM")
hk claude "$(std sid-sym "$WT_SYM")"
if [ "$p_sym" = run ] && [ $rc -eq 0 ] && marked "$out" && grep -q '^ctx-start: repo/wt-symgit' <<<"$out" \
   && lastlog | grep -q ' claude start '; then
  ok "linked worktree with .git symlink to admin dir passes pre-check and injects"
else
  bad "symlink .git worktree pre=$p_sym rc=$rc out=[$out] $(lastlog)"
fi

out=$(std sid-dub "$WT" | GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$C/bin/ctx-hook" claude 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && marked "$out" && grep -q '^ctx-start: warning (.*dubious ownership' <<<"$out" \
   && lastlog | grep -q ' claude warn '; then
  ok "hook injects dubious-ownership warning and logs warn"
else
  bad "hook dubious rc=$rc out=[$out] $(lastlog)"
fi
out=$(std sid-dub2 "$HOME/repo" | GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$C/bin/ctx-hook" claude 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && marked "$out" && grep -q '^ctx-start: warning (.*dubious ownership' <<<"$out" \
   && lastlog | grep -q ' claude warn '; then
  ok "main checkout with dubious ownership gets the warning, not a skip"
else
  bad "hook dubious main checkout rc=$rc out=[$out] $(lastlog)"
fi

# Ancestor warning injection (D41)
AOSP=$HOME/aosp
mkdir -p "$AOSP/.repo/projects/pkgs" "$AOSP/pkgs/core"
(cd "$AOSP" && "$C/bin/ctx-init" --on --topic wsi >/dev/null 2>&1)
git init -q -b main "$AOSP/pkgs/core" && git -C "$AOSP/pkgs/core" commit -q --allow-empty -m init
mv "$AOSP/pkgs/core/.git" "$AOSP/.repo/projects/pkgs/core.git"
ln -s ../../.repo/projects/pkgs/core.git "$AOSP/pkgs/core/.git"
H_AOSP=$S/data/workspaces/aosp/wsi/HANDOFF.md
before_aosp=$(cat "$H_AOSP")
hk claude "$(std sid-aw1 "$AOSP/pkgs/core")"
l2=$(sed -n 2p <<<"$out")
if [ $rc -eq 0 ] && marked "$out" && [ "$l2" = "ctx-start: warning (ancestor context exists, not attached)" ] \
   && grep -qF '~/aosp (dir mode, offset ./pkgs/core)' <<<"$out" \
   && [ "$(cat "$H_AOSP")" = "$before_aosp" ] && lastlog | grep -q ' claude warn '; then
  ok "hook injects ancestor warning for repo-tool sub-git-repo (Claude)"; else bad "hook aosp claude rc=$rc [$out] $(lastlog)"; fi

hk antigravity "$(agy sid-aw2 "$AOSP/pkgs/core")"
msg=$(amsg "$out"); jrc=$?
if [ $rc -eq 0 ] && [ $jrc -eq 0 ] && marked "$msg" && grep -q '^ctx-start: warning ' <<<"$msg" \
   && grep -qF '~/aosp (dir mode, offset ./pkgs/core)' <<<"$msg" \
   && [ "$(cat "$H_AOSP")" = "$before_aosp" ] && lastlog | grep -q ' antigravity warn '; then
  ok "hook injects ancestor warning in Antigravity systemMessage"; else bad "hook aosp antigravity rc=$rc/$jrc [$out] $(lastlog)"; fi

# Submodule inside linked worktree triggers hook warning without attaching
SUBSRC=$S/subsrc; SUPER=$HOME/super
git init -q -b main "$SUBSRC" && git -C "$SUBSRC" commit -q --allow-empty -m init
git init -q -b main "$SUPER" && git -C "$SUPER" commit -q --allow-empty -m init
git -C "$SUPER" -c protocol.file.allow=always submodule -q add "$SUBSRC" sub && git -C "$SUPER" commit -qm sub
git -C "$SUPER" worktree add -q -b sw "$HOME/wsuper/sw" main
git -C "$HOME/wsuper/sw" -c protocol.file.allow=always submodule -q update --init
hk claude "$(std sid-sw0 "$HOME/wsuper/sw")"
before_sw=$(cat "$S/data/workspaces/super/sw/HANDOFF.md")
hk codex "$(std sid-sw1 "$HOME/wsuper/sw/sub")"
msg=$(cmsg "$out" SessionStart); jrc=$?
if [ $rc -eq 0 ] && [ $jrc -eq 0 ] && marked "$msg" && grep -q '^ctx-start: warning ' <<<"$msg" \
   && grep -qF '~/wsuper/sw (worktree, offset ./sub)' <<<"$msg" \
   && [ "$(cat "$S/data/workspaces/super/sw/HANDOFF.md")" = "$before_sw" ] && lastlog | grep -q ' codex warn '; then
  ok "hook injects ancestor warning for submodule inside linked worktree (Codex)"; else bad "hook submod rc=$rc/$jrc [$out] $(lastlog)"; fi

# Multiple ancestors both appear in injected hook warning, while a regular subdir of an enabled sub-git-repo attaches normally
(cd "$AOSP/pkgs/core" && "$C/bin/ctx-init" --on --nested >/dev/null 2>&1)
mkdir -p "$AOSP/pkgs/core/src" "$AOSP/pkgs/core/nested-repo"
git init -q -b main "$AOSP/pkgs/core/nested-repo" && git -C "$AOSP/pkgs/core/nested-repo" commit -q --allow-empty -m init
hk claude "$(std sid-aw3 "$AOSP/pkgs/core/nested-repo")"
if [ $rc -eq 0 ] && marked "$out" && grep -q '^ctx-start: warning ' <<<"$out" \
   && grep -qF '~/aosp/pkgs/core (dir mode, offset ./nested-repo)' <<<"$out" \
   && grep -qF '~/aosp (dir mode, offset ./pkgs/core/nested-repo)' <<<"$out" \
   && lastlog | grep -q ' claude warn '; then
  ok "hook injects all enabled ancestors when multiple exist"; else bad "hook multi warn rc=$rc [$out] $(lastlog)"; fi

hk claude "$(std sid-aw4 "$AOSP/pkgs/core/src")"
if [ $rc -eq 0 ] && marked "$out" && ! grep -q '^ctx-start: warning ' <<<"$out" \
   && grep -q '^ctx-start: choose a topic (' <<<"$out" && grep -q '^  main  ' <<<"$out" && lastlog | grep -q ' claude start '; then
  ok "hook attaches normally inside a regular subdir of an enabled sub-git-repo"; else bad "hook sub-repo subdir rc=$rc [$out] $(lastlog)"; fi

# Log rotation and error tolerance
n0=$(wc -l <"$LOG"); hk claude "$(std sid-n "$S/plain")"; n1=$(wc -l <"$LOG")
python3 -c 'import sys; open(sys.argv[1], "a").write(("x" * 99 + "\n") * 400)' "$LOG"
hk claude "$(std sid-n "$S/plain")"
size=$(wc -c <"$LOG" | tr -d ' ')
if [ $((n1 - n0)) -eq 1 ] && [ "$size" -le 32768 ] && lastlog | grep -q ' claude skip '; then
  ok "log writes one line per run and trims past 32KiB (${size} bytes)"; else bad "log $((n1 - n0)) lines ${size} bytes"; fi

mv "$LOG" "$S/log.orig"; mkdir -p "$LOG"
hk claude "$(std sid-c "$WT")"
if [ $rc -eq 0 ] && marked "$out" && grep -qx 'ctx-session: sid-c already present' <<<"$out"; then
  ok "unwritable log does not affect hook output"; else bad "log failure rc=$rc $out"; fi
rmdir "$LOG"; mv "$S/log.orig" "$LOG"

# First starts killed as the hook timeout kills them, by a signal to the ctx-start process group.
# A stand-in ln on PATH and a pre-commit hook send it once each, when their trigger file exists.
# One ctx-start afterwards, as the rule runs it, must finish the bootstrap.
CK=$S/codek; mkcode "$CK"
mv "$CK/.githooks/pre-commit" "$CK/.githooks/pre-commit.real"
cat >"$CK/.githooks/pre-commit" <<EOF
#!/bin/sh
if [ -f "$S/kill.commit" ]; then
  sig=\$(cat "$S/kill.commit")
  rm -f "$S/kill.commit"
  kill -"\${sig:-TERM}" 0
fi
exec "\$(dirname "\$0")/pre-commit.real" "\$@"
EOF
REAL_PY=$(python3 -c 'import sys; print(sys.executable)')
mkdir -p "$S/shim"
cat >"$S/shim/python3" <<EOF
#!/bin/sh
case "\$*" in *"/_ctx_links.py set "*)
  if [ -f "$S/kill.ln" ]; then
    read -r sig when <"$S/kill.ln"; rm -f "$S/kill.ln"
    [ "\$when" = before ] || "$REAL_PY" "\$@"
    kill -"\$sig" 0
  fi ;;
esac
exec "$REAL_PY" "\$@"
EOF
chmod +x "$CK/.githooks/pre-commit" "$S/shim/python3"
bnd() { python3 "$C/bin/_ctx_links.py" get "$1" worktree; }
# kill_start <worktree> <sid> <signal> <before|after|commit>
kill_start() {
  if [ "$4" = commit ]; then echo "$3" >"$S/kill.commit"; else echo "$3 $4" >"$S/kill.ln"; fi
  out=$(agy "$2" "$1" | CTX_INIT_KILL_BIND="$S/kill.ln" PATH="$S/shim:$PATH" "$CK/bin/ctx-hook" antigravity 2>"$S/hook.err"); rc=$?
  [ $rc -eq 0 ] && [ "$out" = "{}" ] && [ ! -e "$S/kill.ln" ] && [ ! -e "$S/kill.commit" ] \
    || echo "hook rc=$rc [$out] $(cat "$S/hook.err")"
}
# Run ctx-start again and print what is unfinished (resumed <worktree> <workspace> <name> <sid> <status scope>).
# As after any first start, only the session ID added to the committed HANDOFF stays uncommitted.
resumed() {
  local d=$S/data/workspaces/$2/$3 o r st
  o=$(cd "$1" && "$C/bin/ctx-start" --session "$4" 2>&1); r=$?
  [ $r -eq 0 ] && [ "$(sed -n 1p <<<"$o")" = "ctx-start: $2/$3" ] || echo "rc=$r first=[$(sed -n 1p <<<"$o")]"
  [ "$(bnd "$1")" = "$d" ] || echo "binding=[$(bnd "$1")]"
  grep -qx "  - $4" "$d/HANDOFF.md" 2>/dev/null || echo "session-not-added"
  [ -z "$(grep -rlF '{{' "$S/data/workspaces/$2")" ] || echo "placeholders: $(grep -rlF '{{' "$S/data/workspaces/$2")"
  st=$(git -C "$S/data" status --porcelain -- "$5" | grep -vxF " M workspaces/$2/$3/HANDOFF.md")
  [ -z "$st" ] || echo "data: $(tr '\n' ' ' <<<"$st")"
  [ -z "$(git -C "$1" status --porcelain)" ] || echo "checkout: $(git -C "$1" status --porcelain | tr '\n' ' ')"
  [ ! -e "$S/data/.git/ctx-pending/$2/$3" ] || echo "marker-left"
}
leftover_dirs() { find "$S/data/.git" -maxdepth 1 -name 'ctx-init.*' -type d; }

# SIGTERM after the context moved in but before the binding. The rerun must not offer the same-name choices.
git -C "$HOME/repo" worktree add -q -b k-term "$HOME/k-term" main
pre=$(kill_start "$HOME/k-term" sid-kt TERM before)
lastlog | grep -q ' antigravity fail rc=-15 ' && [ -f "$S/data/workspaces/repo/k-term/HANDOFF.md" ] \
  && [ -z "$(bnd "$HOME/k-term")" ] || pre="$pre state: $(lastlog)"
errs=$(resumed "$HOME/k-term" repo k-term sid-kt workspaces/repo/k-term)
if [ -z "$pre$errs" ]; then
  ok "SIGTERM between moving the context in and binding it is finished by the next ctx-start"
else bad "kill before link: $pre $errs"; fi

# The same with SIGKILL, which also skips ctx-init's cleanup trap. A later first start removes the
# temp dir it left once that is an hour old, and keeps a recent one that may belong to a live run.
git -C "$HOME/repo" worktree add -q -b k-kill "$HOME/k-kill" main
pre=$(kill_start "$HOME/k-kill" sid-kk KILL before)
left=$(leftover_dirs)
lastlog | grep -q ' antigravity fail rc=-9 ' && [ -n "$left" ] || pre="$pre state: $(lastlog) left=[$left]"
errs=$(resumed "$HOME/k-kill" repo k-kill sid-kk workspaces/repo/k-kill)
[ -z "$left" ] || touch -t 200001010000 $left
mkdir "$S/data/.git/ctx-init.recent"
git -C "$HOME/repo" worktree add -q -b k-next "$HOME/k-next" main
(cd "$HOME/k-next" && "$C/bin/ctx-start" --session sid-kn >/dev/null 2>&1) || errs="$errs next-start"
[ ! -e "$S/data/.git/ctx-pending/repo/k-next" ] || errs="$errs next-marker-left"
[ "$(leftover_dirs)" = "$S/data/.git/ctx-init.recent" ] || errs="$errs temp-dirs=[$(leftover_dirs)]"
rmdir "$S/data/.git/ctx-init.recent"
if [ -z "$pre$errs" ]; then
  ok "SIGKILL before the binding is finished by the next ctx-start, and its hour-old temp dir is removed later"
else bad "sigkill before link: $pre $errs"; fi

# SIGTERM right after the binding in a new repository, before hook wiring and the commit.
git init -q -b main "$HOME/k-new" && git -C "$HOME/k-new" commit -q --allow-empty -m init
git -C "$HOME/k-new" worktree add -q -b w "$HOME/wt-k/w"
pre=$(kill_start "$HOME/wt-k/w" sid-ka TERM after)
lastlog | grep -q ' antigravity fail rc=-15 ' && [ -n "$(bnd "$HOME/wt-k/w")" ] \
  && [ -n "$(git -C "$S/data" status --porcelain -- workspaces/k-new)" ] || pre="$pre state: $(lastlog)"
errs=$(resumed "$HOME/wt-k/w" k-new w sid-ka workspaces/k-new)
if [ -z "$pre$errs" ]; then
  ok "SIGTERM after the binding of a new workspace is finished by the next ctx-start (commit)"
else bad "kill after link: $pre $errs"; fi

# SIGTERM inside the bootstrap commit of a new workspace, after git add. Files are left staged.
git init -q -b main "$HOME/k-com" && git -C "$HOME/k-com" commit -q --allow-empty -m init
git -C "$HOME/k-com" worktree add -q -b c "$HOME/wt-kc/c"
pre=$(kill_start "$HOME/wt-kc/c" sid-kc TERM commit)
lastlog | grep -q ' antigravity fail rc=-15 ' && [ -n "$(bnd "$HOME/wt-kc/c")" ] \
  && git -C "$S/data" status --porcelain -- workspaces/k-com | grep -q '^A' || pre="$pre state: $(lastlog)"
errs=$(resumed "$HOME/wt-kc/c" k-com c sid-kc workspaces/k-com)
if [ -z "$pre$errs" ]; then
  ok "SIGTERM in the bootstrap commit of a new workspace is finished by the next ctx-start"
else bad "kill in commit: $pre $errs"; fi

# SIGKILL inside the bootstrap commit of a new workspace leaves .git/index.lock and next-index-*.lock.
git init -q -b main "$HOME/k-com9" && git -C "$HOME/k-com9" commit -q --allow-empty -m init
git -C "$HOME/k-com9" worktree add -q -b c9 "$HOME/wt-kc9/c9"
pre=$(kill_start "$HOME/wt-kc9/c9" sid-kc9 KILL commit)
lastlog | grep -q ' antigravity fail rc=-9 ' && [ -n "$(bnd "$HOME/wt-kc9/c9")" ] \
  && [ -f "$S/data/.git/index.lock" ] || pre="$pre state: $(lastlog) lock=$([ -f "$S/data/.git/index.lock" ] && echo yes || echo no)"
errs=$(resumed "$HOME/wt-kc9/c9" k-com9 c9 sid-kc9 workspaces/k-com9)
left_locks=$(find "$S/data/.git" -maxdepth 1 -name '*.lock' ! -name 'ctx*.lock')
[ -z "$left_locks" ] || errs="$errs locks=[$left_locks]"
[ ! -e "$S/data/.git/ctx-git.in-progress" ] || errs="$errs marker-left"
if [ -z "$pre$errs" ]; then
  ok "SIGKILL in the bootstrap commit clears stale index.lock and finishes on the next ctx-start"
else bad "sigkill in commit: $pre $errs"; fi

# SIGTERM before the binding of a new workspace. The rerun finishes from the marker and commits the
# workspace files, skipping an ignored one that git add would refuse.
git init -q -b main "$HOME/k-nb" && git -C "$HOME/k-nb" commit -q --allow-empty -m init
git -C "$HOME/k-nb" worktree add -q -b b "$HOME/wt-kb/b"
pre=$(kill_start "$HOME/wt-kb/b" sid-kb TERM before)
lastlog | grep -q ' antigravity fail rc=-15 ' && [ -f "$S/data/workspaces/k-nb/b/HANDOFF.md" ] \
  && [ -z "$(bnd "$HOME/wt-kb/b")" ] || pre="$pre state: $(lastlog)"
echo '*~' >> "$S/data/.git/info/exclude" && echo bak > "$S/data/workspaces/k-nb/AGENTS.md~"
errs=$(resumed "$HOME/wt-kb/b" k-nb b sid-kb workspaces/k-nb)
if [ -z "$pre$errs" ]; then
  ok "SIGTERM before the link of a new workspace is finished by the next ctx-start"
else bad "kill before link, new workspace: $pre $errs"; fi

# Finishing in an existing workspace commits no workspace-level file, so another session's pending edit stays out.
echo "other session" >> "$S/data/workspaces/repo/AGENTS.md"
git -C "$HOME/repo" worktree add -q -b k-ws "$HOME/k-ws" main
pre=$(kill_start "$HOME/k-ws" sid-kw TERM before)
errs=$(resumed "$HOME/k-ws" repo k-ws sid-kw workspaces/repo/k-ws)
st=$(git -C "$S/data" status --porcelain -- workspaces/repo/AGENTS.md)
[ "$st" = " M workspaces/repo/AGENTS.md" ] || errs="$errs agents=[$st]"
if [ -z "$pre$errs" ]; then
  ok "a finished bootstrap in an existing workspace leaves another session's workspace edit out"
else bad "finish in existing workspace: $pre $errs"; fi

if grep -qF "\`$MARK\`" "$SRC/rules/agent_context.md"; then
  ok "rule documents the exact hook marker"; else bad "rules/agent_context.md missing marker $MARK"; fi

# The hook skips Antigravity subagents, so the rule and the spec must exempt subagents too.
REPO="${CTX_TEST_REPO:-$SRC}"
good=1
for f in "$SRC/rules/agent_context.md" "$REPO/AGENTS.md"; do
  awk '/^## Session Start/ {s = 1; next} /^## / {s = 0} s' "$f" | grep -i subagent | grep -qF 'do not run `ctx-start`' || good=0
done
! grep -qi 'subagent.*runs from step 1' "$REPO/AGENTS.md" || good=0
if [ $good -eq 1 ]; then
  ok "rule and AGENTS.md tell subagents not to run ctx-start"; else bad "subagent exception missing from Session Start"; fi

good=1
grep -qF 'ctx-start: warning' "$SRC/rules/agent_context.md" || good=0
grep -qF 'ctx-start: warning' "$REPO/AGENTS.md" || good=0
grep -qF 'ctx-init: confirm nested workspace' "$SRC/skills/z-ctx-on/SKILL.md" || good=0
grep -qF -- '--nested' "$SRC/skills/z-ctx-on/SKILL.md" || good=0
grep -qF 'ctx-init: confirm nested workspace' "$REPO/AGENTS.md" || good=0
if [ $good -eq 1 ]; then
  ok "rule, z-ctx-on skill, and AGENTS.md document ancestor warning and nested workspace prompt"; else bad "ancestor/nested docs missing"; fi

# Per-turn reminder (ctx-hook <tool> turn -> ctx-remind)
hkt() { out=$(printf '%s' "$2" | "$C/bin/ctx-hook" "$1" turn 2>"$S/hook.err"); rc=$?; }
TODO=$S/data/workspaces/repo/wt-a/TODO.md
OFF='[z-agent turn] End every reply, even a trivial one, with this exact last line: z-agent: off'
n0=$(wc -l <"$LOG")
hkt claude "$(std sid-t1 "$S/plain")"
direct=$(cd "$S/plain" && "$C/bin/ctx-remind" 2>&1)
if [ $rc -eq 0 ] && [ "$out" = "$OFF" ] && [ "$direct" = "$OFF" ] && [ "$(wc -l <"$LOG")" -eq "$n0" ]; then
  ok "turn hook injects only the off line, matching ctx-remind, without a context or strategy"; else bad "turn none rc=$rc [$out] [$direct]"; fi

hkt claude "$(std sid-t2 "$WT")"
if [ $rc -eq 0 ] && [ "$(sed -n 1p <<<"$out")" = "[z-agent turn] End every reply, even a trivial one, with this exact last line: z-agent: on repo/wt-a" ] \
   && [ "$(sed -n 2p <<<"$out")" = "Unless the reply is trivial, check it against these." ] \
   && grep -qF -- "- TODO: no open items in $TODO. Write the task there before the first file edit" <<<"$out" \
   && ! grep -q 'Goal:' <<<"$out"; then
  ok "turn hook shows an empty TODO and no goal line without strategy"; else bad "turn todo-only rc=$rc [$out] $(cat "$S/hook.err")"; fi

printf -- '---\nas_of: 2026-01-01\n---\n## Focus This Quarter\n\n1. G1 first goal\n   → detail\n2. G2 second goal\n- G3 third\n- G4 fourth\n' >"$S/strat/STRATEGY.md"
printf -- '\n- [x] T0 done task (abc1234)\n- [ ] T1 first task → [bg](history/x.md)\n- [ ] T2 second\n' >>"$TODO"
python3 - "$H" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
open(p, "w").write(re.sub(r"(?m)^metrics:.*$", "metrics: [G1]", s, count=1))
PY
hkt codex "$(std sid-t3 "$WT")"
msg=$(cmsg "$out" UserPromptSubmit); jrc=$?
if [ $rc -eq 0 ] && [ $jrc -eq 0 ] && grep -q '^- Goal: metrics G1\. Stay within the focus below' <<<"$msg" \
   && grep -qx '  1\. G1 first goal' <<<"$msg" && grep -qx '  - G3 third' <<<"$msg" \
   && ! grep -q 'G4\|detail' <<<"$msg" \
   && grep -qxF -- "- TODO: 2 open in $TODO, next \"T1 first task\". Add new work there before its first file edit." <<<"$msg" \
   && [ "$(nbytes "$msg")" -le 1000 ]; then
  ok "turn hook shows goal, three focus lines, and the next open TODO ($(nbytes "$msg") bytes)"; else bad "turn full rc=$rc/$jrc [$out]"; fi

hkt claude "$(std sid-t4 "$S/plain")"
if [ $rc -eq 0 ] && [ "$(sed -n 1p <<<"$out")" = "$OFF" ] && grep -q '^- Goal: stay within the focus below' <<<"$out" \
   && ! grep -q 'TODO' <<<"$out"; then
  ok "turn hook shows the off line and only the strategy part outside a context"; else bad "turn strategy-only rc=$rc [$out]"; fi

hkt claude "$(std sid-q "$N1")"
o1=$out
hkt claude "$(std sid-t6 "$N1")"
o2=$out
(cd "$N1" && "$C/bin/ctx-start" --session sid-t6 --topic main >/dev/null 2>&1)
hkt claude "$(std sid-t6 "$N1")"
if grep -qxF "$OFF" <<<"$o1" && grep -q '^- Goal: stay within the focus below' <<<"$o1" && ! grep -q 'TODO' <<<"$o1" \
   && grep -qxF "$OFF" <<<"$o2" && grep -q '^- TODO: ' <<<"$o2" \
   && grep -q 'last line: z-agent: on one/main$' <<<"$out" && grep -q '^- TODO: ' <<<"$out"; then
  ok "turn hook shows on only for a session bound to the topic, and off for no-topic and unbound sessions"; else bad "turn no-topic [$o1] [$o2] [$out]"; fi

git -C "$HOME/repo" worktree add -q -b wt-b "$HOME/wt-b" main
mkdir -p "$S/data/workspaces/repo/wt-b"
printf -- '---\nbranch: other\n---\n' >"$S/data/workspaces/repo/wt-b/HANDOFF.md"
hkt claude "$(std sid-t11 "$HOME/wt-b")"
if [ $rc -eq 0 ] && [ "$(sed -n 1p <<<"$out")" = "$OFF" ]; then
  ok "turn hook shows off in an unlinked worktree that meets a same-name context"; else bad "turn unlinked [$out]"; fi

n0=$(wc -l <"$LOG")
hkt antigravity "$(agy sid-t5 "$WT" ', "executionId": "e1", "initialNumSteps": 1, "lastUserInput": "a"')"
m1=$(amsg "$out"); rc1=$rc
hkt antigravity "$(agy sid-t5 "$WT" ', "executionId": "e1", "initialNumSteps": 11, "lastUserInput": "a"')"
o2=$out; n1=$(wc -l <"$LOG")
hkt antigravity "$(agy sid-t5 "$WT" ', "executionId": "e2", "initialNumSteps": 14, "lastUserInput": "a"')"
m3=$(amsg "$out")
hkt antigravity "$(agy sid-t6 "$WT" ', "executionId": "e1", "parentConversationId": "p"')"
if [ $rc1 -eq 0 ] && grep -q '^\[z-agent turn\]' <<<"$m1" && [ "$o2" = "{}" ] && [ "$n1" -eq "$n0" ] \
   && grep -q '^\[z-agent turn\]' <<<"$m3" && [ "$out" = "{}" ] && [ -f "$HOME/.local/state/z-agent/turn/sid-t5" ] \
   && lastlog | grep -q ' antigravity turn-subagent parent=yes '; then
  ok "Antigravity turn hook injects once per executionId and skips subagents"; else bad "agy turn [$m1] [$o2] [$m3] [$out] $n0/$n1"; fi

hkt antigravity "$(agy sid-t7 "$WT" ', "lastUserInput": "a"')"; m1=$(amsg "$out")
hkt antigravity "$(agy sid-t7 "$WT" ', "lastUserInput": "a"')"; o2=$out
hkt antigravity "$(agy sid-t8 "$WT")"; o3=$out
if grep -q '^\[z-agent turn\]' <<<"$m1" && [ "$o2" = "{}" ] && [ "$o3" = "{}" ] \
   && lastlog | grep -q ' antigravity turn-nokey parent=no sid=sid-t8 '; then
  ok "Antigravity turn hook falls back to lastUserInput and skips without either key"; else bad "agy turn keys [$m1] [$o2] [$o3]"; fi

mv "$S/strat/STRATEGY.md" "$S/strat/STRATEGY.off"
hkt antigravity "$(agy sid-t10 "$S/plain" ', "executionId": "e1"')"; m1=$(amsg "$out")
hkt antigravity "$(agy sid-t10 "$S/plain" ', "executionId": "e1"')"; o2=$out
mv "$S/strat/STRATEGY.off" "$S/strat/STRATEGY.md"
if [ "$m1" = "$OFF" ] && [ "$o2" = "{}" ]; then
  ok "Antigravity off line without a context or strategy is injected once per executionId"; else bad "agy turn off [$m1] [$o2]"; fi

CS=$S/code-slow; mkcode "$CS"
printf '#!/usr/bin/env bash\nsleep 5\n' >"$CS/bin/ctx-remind"
out=$(printf '%s' "$(std sid-t9 "$WT")" | CTX_HOOK_LIMIT=0.5 "$CS/bin/ctx-hook" claude turn 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && [ -z "$out" ] && lastlog | grep -q ' claude turn-timeout parent=- sid=sid-t9 '; then
  ok "turn hook failures are logged with a turn- prefix"; else bad "turn timeout rc=$rc [$out] $(lastlog)"; fi

if grep -qF '`[z-agent turn]`' "$SRC/rules/agent_context.md" && grep -qF '`[z-agent turn]`' "$SRC/rules/agent_strategy.md" \
   && grep -qF '[z-agent turn]' "$SRC/bin/ctx-remind"; then
  ok "rules document the exact turn reminder marker"; else bad "turn marker missing from rules or ctx-remind"; fi

if grep -qF '`Status line:`' "$SRC/rules/agent_context.md" && grep -qF '`Status line:`' "$SRC/rules/agent_strategy.md" \
   && grep -qF 'Status line: z-agent: on ' "$SRC/bin/ctx-start" && grep -qF 'Status line: z-agent: off ' "$SRC/bin/ctx-start" \
   && grep -qF 'Status line: z-agent: off ' "$SRC/bin/ctx-init"; then
  ok "rules document the exact mid-turn Status line marker"; else bad "Status line marker missing from rules or scripts"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
