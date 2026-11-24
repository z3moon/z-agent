#!/usr/bin/env bash
# Test dir-mode ctx-start and ctx-session (topic picker, auto-binding, rebinding, duplicate IDs, budget).
#
# Usage  tests/test_dir_start.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
export HOME=$S/home
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

W=$Z_AGENT_CONTEXT/workspaces
START="$(cd "$BIN" && pwd -P)/ctx-start"
today=$(date +%F)
mkdir -p "$HOME" "$Z_AGENT_STRATEGY"
printf '# s\n' > "$Z_AGENT_STRATEGY/STRATEGY.md"
printf '# p\n' > "$Z_AGENT_STRATEGY/principles.md"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
data_commit() { git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m "$1"; }
on() { (cd "$1" && shift && "$BIN/ctx-init" --on "$@" >/dev/null 2>&1); }
r()  { local d=$1 c=$2; shift 2; (cd "$d" && "$BIN/$c" "$@" 2>&1); }
ag() { local i=$1 d=$2 c=$3; shift 3; (cd "$d" && ANTIGRAVITY_CONVERSATION_ID=$i "$BIN/$c" "$@" 2>&1); }
topic_of() { sed -n 's/^topic     : //p' <<<"$1"; }
first() { head -1 <<<"$1"; }
footer_bytes() { sed -n 's/^--- ctx-start output \([0-9]*\) bytes.*/\1/p' <<<"$1"; }
st() {
  local i=$1 d=$2
  shift 2
  if [ "$i" = - ]; then
    (cd "$d" && "$BIN/ctx-start" "$@" >"$S/out" 2>"$S/err")
  else
    (cd "$d" && ANTIGRAVITY_CONVERSATION_ID=$i "$BIN/ctx-start" "$@" >"$S/out" 2>"$S/err")
  fi
  rc=$?
  out=$(cat "$S/out")
  err=$(grep -v '^ctx: .* overridden by AGENT_CONTEXT_' "$S/err" || true)
}
ids() {
  python3 - "$1" <<'PY'
import re, sys
out, inside = [], False
for line in open(sys.argv[1]).read().split("\n")[1:]:
    if line.strip() == "---":
        break
    if inside and re.match(r"\s*- ", line):
        out.append(line.split("-", 1)[1].strip())
        continue
    inside = False
    if line.startswith("sessions:"):
        v = line.split(":", 1)[1].strip()
        out += [x.strip() for x in v.strip("[]").split(",") if x.strip()]
        inside = not v
print(" ".join(out))
PY
}
set_sessions() {
  python3 - "$@" <<'PY'
import re, sys
path, repl = sys.argv[1], "\n".join(sys.argv[2:])
s = open(path).read()
open(path, "w").write(re.sub(r"^sessions:.*\n( *- .*\n)*", repl + "\n", s, count=1, flags=re.M))
PY
}
set_updated() {
  python3 - "$@" <<'PY'
import re, sys
path, value = sys.argv[1:3]
s = open(path).read()
open(path, "w").write(re.sub(r"^updated: .*$", "updated: " + value, s, count=1, flags=re.M))
PY
}
rest_of() {
  python3 - "$1" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
sys.stdout.write(re.sub(r"^sessions:.*\n( *- .*\n)*", "", s, count=1, flags=re.M))
PY
}

# Disabled directory skips
mkdir -p "$HOME/plain"
st sid-z "$HOME/plain" --session sid-z --topic main
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: skip (not a linked worktree) $HOME/plain" ] \
   && [ ! -e "$HOME/plain/.agent-context" ]; then
  ok "disabled directory skips even when --topic is passed"; else bad "skip rc=$rc $out $err"; fi

# Single topic
N=$HOME/notes
mkdir -p "$N"
on "$N"
HM=$W/notes/main/HANDOFF.md
st sid-a "$N" --session sid-a
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/main" ] && grep -qx 'ctx-session: sid-a added (topic main)' <<<"$out" \
   && [ "$(ids "$HM")" = "sid-a" ] && grep -qF "1. $N/.agent-context/main/HANDOFF.md (" <<<"$out" \
   && grep -qF "$Z_AGENT_STRATEGY/STRATEGY.md" <<<"$out" && [ "$(topic_of "$out")" = main ] \
   && grep -q '^--- workspace AGENTS.md' <<<"$out" && grep -qF -- 'Pass --topic main to ctx-*' <<<"$out"; then
  ok "single topic binds and prints HANDOFF, strategy, workspace, and status"; else bad "single topic rc=$rc $out $err"; fi
n=$(footer_bytes "$out"); real=$(wc -c <"$S/out" | tr -d ' ')
if [ -n "$n" ] && [ "$n" = "$real" ]; then
  ok "footer byte count matches actual output ($real)"; else bad "byte count shown=[$n] real=$real"; fi

st sid-a "$N" --session sid-a
if [ $rc -eq 0 ] && grep -qx 'ctx-session: sid-a already present (topic main)' <<<"$out" && [ "$(ids "$HM")" = "sid-a" ]; then
  ok "repeat start keeps binding idempotent"; else bad "repeat start rc=$rc $out $err"; fi

st sid-e "$N"
if [ $rc -eq 0 ] && grep -qx 'ctx-session: sid-e added (topic main)' <<<"$out" && [ "$(ids "$HM")" = "sid-a sid-e" ]; then
  ok "uses env session ID when --session is omitted"; else bad "env ID rc=$rc $out $err"; fi

st - "$N"
if [ $rc -eq 0 ] && grep -qx "ctx-session: $today-1 added (topic main)" <<<"$out" && [ "$(ids "$HM")" = "sid-a sid-e $today-1" ]; then
  ok "generates date ID when no session ID is present"; else bad "date ID rc=$rc $out $err"; fi
set_sessions "$HM" 'sessions:' '  - sid-a'

# Multiple topics
on "$N" --topic b
HB=$W/notes/b/HANDOFF.md
set_updated "$HM" 2000-01-01
set_updated "$HB" 2000-01-02
python3 - "$HB" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
open(p, "w").write(s.replace("Work has not started yet.", "Working on\ntopic b. Second sentence."))
PY
data_commit two
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st sid-n "$N" --session sid-n
lb=$(grep -n '^  b     2000-01-02  Working on topic b\.$' <<<"$out" | cut -d: -f1)
lm=$(grep -n '^  main  2000-01-01  Work has not started yet\.$' <<<"$out" | cut -d: -f1)
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose a topic (notes, this session is not bound to a topic)" ] \
   && [ -n "$lb" ] && [ -n "$lm" ] && [ "$lb" -lt "$lm" ] && ! grep -q 'Second sentence' <<<"$out" \
   && grep -qxF "Next: ask the user to pick a topic from the list below and run $START --session sid-n --topic <topic>." <<<"$out" \
   && grep -q '^--- workspace AGENTS.md' <<<"$out" && ! grep -q '^--- promotion triggers' <<<"$out" \
   && ! grep -q '^--- Files to read' <<<"$out" && ! grep -qF "$Z_AGENT_STRATEGY/STRATEGY.md" <<<"$out"; then
  ok "unbound session lists topics by recency plus workspace only"; else bad "picker rc=$rc $out $err"; fi
if cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before" && [ -z "$(data_status)" ]; then
  ok "topic picker writes nothing"; else bad "dirty after picker [$(data_status)]"; fi
st - "$N"
if [ $rc -eq 0 ] && grep -qxF "Next: ask the user to pick a topic from the list below and run $START --topic <topic>." <<<"$out"; then
  ok "omits --session in Next command when no session ID exists"; else bad "no-ID picker rc=$rc $out $err"; fi

st sid-n "$N" --session sid-n --topic b
s=$(ag sid-n "$N" ctx-status)
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/b" ] && grep -qx 'ctx-session: sid-n added (topic b)' <<<"$out" \
   && [ "$(ids "$HB")" = "sid-n" ] && [ "$(topic_of "$out")" = b ] && [ "$(topic_of "$s")" = b ]; then
  ok "binding with --topic lets other ctx-* resolve by session ID"; else bad "--topic bind rc=$rc $out $err $s"; fi

# Topic rebinding confirmation (--rebind)
SAVE="$(cd "$BIN" && pwd -P)/ctx-save"
on "$N" --topic c
HC=$W/notes/c/HANDOFF.md
echo "c edit" >> "$HC"
echo "b edit" >> "$HB"
mkdir -p "$W/notes/b/history" "$W/notes/b/00_playground"
printf '# 2026-11-21 — note\n' > "$W/notes/b/history/2026-11-21-note.md"
printf 'scratch\n' > "$W/notes/b/00_playground/scratch.txt"
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st sid-n "$N" --session sid-n --topic main
n=$(footer_bytes "$out"); real=$(wc -c <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm switching topic (notes, b -> main)" ] \
   && grep -qxF 'Session ID sid-n is already bound to topic b. Nothing was written.' <<<"$out" \
   && grep -qxF 'Uncommitted changes in b (2 files):' <<<"$out" \
   && grep -qF 'HANDOFF.md' <<<"$out" && grep -qF 'history/2026-11-21-note.md' <<<"$out" \
   && ! grep -qF 'scratch.txt' <<<"$out" && ! grep -qF 'c/HANDOFF.md' <<<"$out" \
   && grep -qF "$SAVE --topic b \"<summary>\"" <<<"$out" \
   && grep -qF "$START --session sid-n --topic main --rebind" <<<"$out" \
   && grep -qF 'No : keep topic b' <<<"$out" \
   && [ -n "$n" ] && [ "$n" = "$real" ] \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before" \
   && [ ! -e "$N/.agent-context/00_playground/ctx-start-workspace.txt" ]; then
  ok "switching from dirty topic prompts with scoped dirty list and writes nothing"; else bad "rebind dirty rc=$rc $out $err"; fi

st sid-n "$N" --topic main
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm switching topic (notes, b -> main)" ] \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "env session ID also triggers topic-switch confirmation without --session"; else bad "rebind env rc=$rc $out $err"; fi

ag sid-n "$N" ctx-save --topic b "save before switch" >/dev/null
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st sid-n "$N" --session sid-n --topic main
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm switching topic (notes, b -> main)" ] \
   && grep -qxF 'Uncommitted changes in b: none.' <<<"$out" \
   && ! grep -qF 'ctx-save' <<<"$out" \
   && grep -qxF "  Yes: run $START --session sid-n --topic main --rebind" <<<"$out" \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "switching from clean topic ignores dirty sibling topic and omits save step"; else bad "rebind clean rc=$rc $out $err"; fi

rest_of "$HB" > "$S/hb.rest"
st sid-n "$N" --session sid-n --topic main --rebind
s=$(ag sid-n "$N" ctx-status); rcs=$?
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/main" ] \
   && grep -qx 'ctx-session: sid-n added (topic main), removed from topic b' <<<"$out" \
   && [ "$(ids "$HM")" = "sid-a sid-n" ] && [ "$(ids "$HB")" = "" ] && grep -qx 'sessions: \[\]' "$HB" \
   && [ "$(rest_of "$HB")" = "$(cat "$S/hb.rest")" ] && [ $rcs -eq 0 ] && [ "$(topic_of "$s")" = main ] \
   && grep -q '^--- promotion triggers ---$' <<<"$out"; then
  ok "--rebind moves session ID without altering other HANDOFF lines"; else bad "rebind rc=$rc/$rcs $out $err $s"; fi

st sid-n "$N" --session sid-n --topic main
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/main" ] \
   && grep -qx 'ctx-session: sid-n already present (topic main)' <<<"$out"; then
  ok "same-topic --topic does not prompt for rebind"; else bad "same topic rc=$rc $out $err"; fi

st sid-n "$N" --session sid-n --topic main --rebind
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/main" ] \
   && grep -qx 'ctx-session: sid-n already present (topic main)' <<<"$out"; then
  ok "--rebind on same topic stays idempotent"; else bad "same topic --rebind rc=$rc $out $err"; fi

st - "$N" --topic b
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/b" ] \
   && grep -qx "ctx-session: $today-1 added (topic b)" <<<"$out"; then
  ok "--topic without session ID binds directly without rebind prompt"; else bad "no-sid --topic rc=$rc $out $err"; fi
set_sessions "$HB" 'sessions: []'
data_commit save-c

st sid-n "$N" --session sid-n
if [ $rc -eq 0 ] && grep -qx 'ctx-session: sid-n already present (topic main)' <<<"$out" && [ "$(topic_of "$out")" = main ]; then
  ok "bound session resolves without --topic"; else bad "bound start rc=$rc $out $err"; fi

# Same ID in two topics
set_sessions "$HM" 'sessions:' '  - sid-a' '  - sid-d'
set_sessions "$HB" 'sessions: [sid-d, sid-x]'
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st sid-d "$N" --session sid-d
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose a topic (notes, session ID sid-d is bound to multiple topics)" ] \
   && grep -qx '⚠ Session ID sid-d is bound to multiple topics (b, main). Binding to the chosen topic removes this ID from the others.' <<<"$out" \
   && ! grep -q '^--- promotion triggers' <<<"$out" && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "duplicate session ID prompts topic choice without modifying files"; else bad "dup ID rc=$rc $out $err"; fi
st sid-d "$N" --session sid-d --topic main
if [ $rc -eq 0 ] && grep -qx 'ctx-session: sid-d already present (topic main), removed from topic b' <<<"$out" \
   && [ "$(ids "$HM")" = "sid-a sid-d" ] && [ "$(ids "$HB")" = "sid-x" ] && grep -qx '  - sid-x' "$HB"; then
  ok "choosing a topic cleans duplicate ID from sibling and writes block format"; else bad "resolve dup rc=$rc $out $err"; fi
set_sessions "$HM" 'sessions:' '  - sid-a' '  - sid-d2'
set_sessions "$HB" 'sessions:' '  - sid-x' '  - sid-d2'
st sid-d2 "$N" --session sid-d2 --topic c
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/c" ] \
   && grep -qx 'ctx-session: sid-d2 added (topic c), removed from topic b, main' <<<"$out" \
   && [ "$(ids "$HC")" = "sid-d2" ]; then
  ok "duplicate session ID resolves to a third topic without rebind prompt"; else bad "resolve dup third rc=$rc $out $err"; fi
set_sessions "$HM" 'sessions:' '  - sid-a' '  - sid-d'
set_sessions "$HB" 'sessions:' '  - sid-x'
set_sessions "$HC" 'sessions: []'

# Env session ID differs from --session (relay)
st worker-x "$N" --session orch --topic b
if [ $rc -eq 0 ] && grep -qx 'ctx-session: orch added (topic b)' <<<"$out" && [ "$(ids "$HB")" = "sid-x orch" ] \
   && ! grep -q worker-x "$HM" "$HB" && [ "$(topic_of "$out")" = b ]; then
  ok "binds --session ID and leaves unbound env ID alone"; else bad "relay rc=$rc $out $err"; fi
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st worker-x "$N" --session orch --topic main
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm switching topic (notes, b -> main)" ] \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "relay --session bound to another topic prompts before rebinding"; else bad "relay rebind prompt rc=$rc $out $err"; fi
st worker-x "$N" --session orch --topic main --rebind
if [ $rc -eq 0 ] && grep -qx 'ctx-session: orch added (topic main), removed from topic b' <<<"$out" \
   && [ "$(ids "$HB")" = "sid-x" ]; then
  ok "relay --session rebinds when --rebind is passed"; else bad "relay --rebind rc=$rc $out $err"; fi
set_sessions "$HM" 'sessions:' '  - sid-a' '  - sid-d'
set_sessions "$HB" 'sessions:' '  - sid-x' '  - orch'
set_sessions "$HM" 'sessions:' '  - sid-a' '  - sid-d' '  - worker-y'
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st worker-y "$N" --session orch2 --topic b
if [ $rc -ne 0 ] && grep -q 'worker-y is bound to topic main' <<<"$err" && grep -qF -- '--session (orch2)' <<<"$err" \
   && [ -z "$out" ] && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "stops before binding when env ID is bound to another topic"; else bad "relay conflict rc=$rc $out $err"; fi
out=$(cd "$N" && ANTIGRAVITY_CONVERSATION_ID=sid-a CODEX_THREAD_ID=sid-b "$BIN/ctx-start" --session sid-a 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'conflicting session ID' <<<"$out" && cmp -s "$HM" "$S/hm.before"; then
  ok "stops when two session env vars conflict"; else bad "two env vars rc=$rc $out"; fi

# Invalid --topic and --session
st sid-a "$N" --session sid-a --topic nope
rc1=$rc; e1=$err
st sid-a "$N" --session sid-a --topic ../x
if [ $rc1 -ne 0 ] && grep -q 'topic nope does not exist' <<<"$e1" && [ $rc -ne 0 ] && grep -q 'topic name must use' <<<"$err" \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "missing or invalid --topic stops without writing"; else bad "bad --topic rc=$rc1/$rc $e1 $err"; fi
st sid-a "$N" --session 'a b'
if [ $rc -ne 0 ] && grep -q 'session ID must use' <<<"$err" && cmp -s "$HM" "$S/hm.before"; then
  ok "rejects malformed session ID"; else bad "bad ID rc=$rc $out $err"; fi
st sid-a "$N" --session sid-a --rebind
rc1=$rc; e1=$err
st sid-a "$N" --session sid-a --topic main --existing continue --rebind
if [ $rc1 -ne 0 ] && grep -qF -- '--rebind requires --topic' <<<"$e1" \
   && [ $rc -ne 0 ] && grep -qF -- '--existing is only used in worktrees' <<<"$err" \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "rejects misplaced --rebind flag combinations without writing"; else bad "bad --rebind rc=$rc1/$rc $e1 $err"; fi

# ctx-session
out=$(r "$N" ctx-session zz); rc=$?
if [ $rc -ne 0 ] && grep -qF -- '--topic' <<<"$out" && ! grep -q zz "$HM" "$HB"; then
  ok "dir-mode ctx-session requires --topic"; else bad "ctx-session no --topic rc=$rc $out"; fi
set_sessions "$HM" 'sessions:' "  - $today-1"
set_sessions "$HB" 'sessions: []'
out=$(r "$N" ctx-session --topic b); rc=$?
if [ $rc -eq 0 ] && grep -qx "ctx-session: $today-1 added (topic b)" <<<"$out" && [ "$(ids "$HM")" = "$today-1" ] \
   && [ "$(ids "$HB")" = "$today-1" ]; then
  ok "date-generated IDs are not removed from sibling topics"; else bad "date ID move rc=$rc $out"; fi

# Output budget
AG=$W/notes/AGENTS.md
cp "$AG" "$S/ag.orig"
{ printf '# notes\n\n'; for i in $(seq 1 300); do printf -- '- line %03d padding padding padding padding\n' "$i"; done; } > "$AG"
set_sessions "$HM" 'sessions:' '  - sid-a'
set_sessions "$HB" 'sessions: []'
data_commit budget
PGW=$N/.agent-context/00_playground/ctx-start-workspace-sid-q.txt
PGW2=$N/.agent-context/00_playground/ctx-start-workspace-sid-r.txt
st sid-q "$N" --session sid-q
bytes=$(wc -c <"$S/out" | tr -d ' '); lines=$(wc -l <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$bytes" -le 9000 ] && [ "$lines" -le 240 ] && grep -qF "1. $PGW (" <<<"$out" \
   && grep -q '^  main  ' <<<"$out" && ! grep -q 'line 150' <<<"$out" \
   && [ "$(cat "$PGW")" = "$(r "$N" ctx-workspace)" ] && [ -z "$(data_status)" ]; then
  ok "topic picker enforces budget and spills workspace output ($bytes bytes, $lines lines)"
else bad "picker budget rc=$rc bytes=$bytes lines=$lines [$(data_status)] $(head -20 "$S/out")"; fi
st sid-r "$N" --session sid-r
if [ $rc -eq 0 ] && grep -qF "1. $PGW2 (" <<<"$out" && [ -f "$PGW" ] && [ -f "$PGW2" ]; then
  ok "concurrent sessions in workspace picker spill to separate session-suffixed files"
else bad "concurrent spill rc=$rc pgw=$(ls "$N/.agent-context/00_playground")"; fi
PGT=$N/.agent-context/main/00_playground/ctx-start-workspace-sid-a.txt
st sid-a "$N" --session sid-a
bytes=$(wc -c <"$S/out" | tr -d ' '); lines=$(wc -l <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$bytes" -le 9000 ] && [ "$lines" -le 240 ] && grep -qF "$PGT" <<<"$out" && [ -f "$PGT" ] \
   && grep -q '^--- promotion triggers ---$' <<<"$out"; then
  ok "bound session spills into topic 00_playground ($bytes bytes, $lines lines)"; else bad "bound budget rc=$rc bytes=$bytes lines=$lines $(head -20 "$S/out")"; fi
printf 'stale\n' > "$N/.agent-context/00_playground/ctx-start-workspace-old.txt"
touch -t 200001010000 "$N/.agent-context/00_playground/ctx-start-workspace-old.txt"
printf 'keep\n' > "$N/.agent-context/00_playground/user-note.txt"
cp "$S/ag.orig" "$AG"
st sid-q "$N" --session sid-q
if [ $rc -eq 0 ] && [ ! -e "$PGW" ] && [ -f "$PGW2" ] && [ ! -e "$N/.agent-context/00_playground/ctx-start-workspace-old.txt" ] \
   && [ -f "$N/.agent-context/00_playground/user-note.txt" ] \
   && grep -qx '# notes' <<<"$out" && ! grep -q '^--- Files to read' <<<"$out"; then
  ok "cleans up own and stale spill files while preserving other live session spills and user files"
else bad "restore inline rc=$rc ls=[$(ls "$N/.agent-context/00_playground")] $(cat "$S/out")"; fi
rm -f "$PGW2" "$N/.agent-context/00_playground/user-note.txt"

# No topics
N2=$HOME/notes2
mkdir -p "$N2"
on "$N2"
mv "$W/notes2/main" "$W/notes2/_archive/main"
st sid-q "$N2" --session sid-q
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose a topic (notes2, no topics exist)" ] && grep -qx '  (none)' <<<"$out" \
   && grep -qF '/z-ctx-on <topic>' <<<"$out"; then
  ok "empty topic list shows (none) and /z-ctx-on hint"; else bad "no topics rc=$rc $out $err"; fi

# Git checkout dir mode and worktree rejection
P=$HOME/dev/proj
git init -q -b main "$P" && mkdir -p "$P/src" && git -C "$P" commit -q --allow-empty -m init
on "$P/src"
st sid-p "$P/src" --session sid-p
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: dev-proj/main" ] && grep -qF "1. $P/.agent-context/main/HANDOFF.md (" <<<"$out" \
   && [ "$(ids "$W/dev-proj/main/HANDOFF.md")" = "sid-p" ]; then
  ok "git subdir binds to repo root topic"; else bad "git dir rc=$rc $out $err"; fi
git -C "$P" worktree add -q -b wt-x "$S/wt/wt-x" main
st sid-p "$S/wt/wt-x" --session sid-p --topic main
rc1=$rc; e1=$err
st sid-p "$S/wt/wt-x" --session sid-p --topic main --rebind
rc2=$rc; e2=$err
st sid-p "$S/wt/wt-x" --session sid-p --rebind
if [ $rc1 -ne 0 ] && grep -q 'worktrees do not use topics' <<<"$e1" \
   && [ $rc2 -ne 0 ] && grep -q 'worktrees do not use topics' <<<"$e2" \
   && [ $rc -ne 0 ] && grep -qF -- '--rebind requires --topic' <<<"$err" \
   && [ ! -e "$S/wt/wt-x/.agent-context" ]; then
  ok "worktree ctx-start rejects --topic and --rebind"; else bad "worktree --topic/--rebind rc=$rc1/$rc2/$rc $e1 $e2 $err"; fi

# Ancestor context warnings (D41) warn naming all enabled ancestors without attaching
mkdir -p "$N/plain-sub"
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st sid-w1 "$N/plain-sub" --session sid-w1
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: warning (ancestor context exists, not attached)" ] \
   && grep -qF 'Current directory: ./plain-sub (~/notes/plain-sub)' <<<"$out" \
   && grep -qF '~/notes (dir mode, offset ./plain-sub)' <<<"$out" \
   && [ ! -e "$N/plain-sub/.agent-context" ] && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "non-git subdir under dir-mode ancestor warns without attaching"; else bad "non-git ancestor warn rc=$rc $out $err"; fi

# Sub-git-repo with symlinked .git (repo-tool layout) under dir-mode ancestor
AOSP=$HOME/aosp
mkdir -p "$AOSP/.repo/projects/pkgs" "$AOSP/pkgs/core/src"
on "$AOSP" --topic wsi
git init -q -b main "$AOSP/pkgs/core" && git -C "$AOSP/pkgs/core" commit -q --allow-empty -m init
mv "$AOSP/pkgs/core/.git" "$AOSP/.repo/projects/pkgs/core.git"
ln -s ../../.repo/projects/pkgs/core.git "$AOSP/pkgs/core/.git"
HA=$W/aosp/wsi/HANDOFF.md
cp "$HA" "$S/ha.before"
st sid-w2 "$AOSP/pkgs/core" --session sid-w2
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: warning (ancestor context exists, not attached)" ] \
   && grep -qF 'Current directory: ./pkgs/core (~/aosp/pkgs/core)' <<<"$out" \
   && grep -qF '~/aosp (dir mode, offset ./pkgs/core)' <<<"$out" \
   && [ ! -e "$AOSP/pkgs/core/.agent-context" ] && cmp -s "$HA" "$S/ha.before"; then
  ok "repo-tool sub-git-repo (.git symlink) warns naming ancestor without attaching"; else bad "aosp warn rc=$rc $out $err"; fi

st sid-w2b "$AOSP/pkgs/core/src" --session sid-w2b
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: warning (ancestor context exists, not attached)" ] \
   && grep -qF 'Current directory: ./pkgs/core/src (~/aosp/pkgs/core/src)' <<<"$out" \
   && grep -qF '~/aosp (dir mode, offset ./pkgs/core/src)' <<<"$out"; then
  ok "subdir inside sub-git-repo warns with full relative offset"; else bad "aosp subdir warn rc=$rc $out $err"; fi

# Once the sub-git-repo is enabled with --nested, its root and subdirs attach normally without warning
on "$AOSP/pkgs/core" --nested
st sid-w3 "$AOSP/pkgs/core/src" --session sid-w3
if [ $rc -eq 0 ] && [ "$(first "$out")" != "ctx-start: warning (ancestor context exists, not attached)" ] \
   && grep -q '^Topic for this session: main' <<<"$out"; then
  ok "enabled sub-git-repo subdir attaches to its own workspace without warning"; else bad "enabled nested subdir rc=$rc $out $err"; fi

# Multiple ancestors (outer dir-mode + inner dir-mode) both appear in warning
mkdir -p "$AOSP/pkgs/core/nested-sub"
git init -q -b main "$AOSP/pkgs/core/nested-sub" && git -C "$AOSP/pkgs/core/nested-sub" commit -q --allow-empty -m init
st sid-w4 "$AOSP/pkgs/core/nested-sub" --session sid-w4
l_inner=$(grep -nF '~/aosp/pkgs/core (dir mode, offset ./nested-sub)' <<<"$out" | cut -d: -f1)
l_outer=$(grep -nF '~/aosp (dir mode, offset ./pkgs/core/nested-sub)' <<<"$out" | cut -d: -f1)
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: warning (ancestor context exists, not attached)" ] \
   && [ -n "$l_inner" ] && [ -n "$l_outer" ] && [ "$l_inner" -lt "$l_outer" ]; then
  ok "multiple enabled ancestors are all listed in ctx-start warning"; else bad "multi warn rc=$rc $out $err"; fi

# Submodule inside a linked worktree warns naming the worktree ancestor without attaching
SUBSRC=$S/subsrc; SUPER=$HOME/dev/super
git init -q -b main "$SUBSRC" && git -C "$SUBSRC" commit -q --allow-empty -m init
git init -q -b main "$SUPER" && git -C "$SUPER" commit -q --allow-empty -m init
git -C "$SUPER" -c protocol.file.allow=always submodule -q add "$SUBSRC" sub && git -C "$SUPER" commit -qm sub
git -C "$SUPER" worktree add -q -b sw "$HOME/wsuper/sw" main
git -C "$HOME/wsuper/sw" -c protocol.file.allow=always submodule -q update --init
st sid-sw "$HOME/wsuper/sw" --session sid-sw
HSW=$W/dev-super/sw/HANDOFF.md
cp "$HSW" "$S/hsw.before"
st sid-sub "$HOME/wsuper/sw/sub" --session sid-sub
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: warning (ancestor context exists, not attached)" ] \
   && grep -qF 'Current directory: ./sub (~/wsuper/sw/sub)' <<<"$out" \
   && grep -qF '~/wsuper/sw (worktree, offset ./sub)' <<<"$out" \
   && [ ! -e "$HOME/wsuper/sw/sub/.agent-context" ] && cmp -s "$HSW" "$S/hsw.before"; then
  ok "submodule inside linked worktree warns naming worktree without attaching"; else bad "submodule warn rc=$rc $out $err"; fi

# Disabling an ancestor turns child back into silent skip
(cd "$AOSP" && "$BIN/ctx-init" --off >/dev/null 2>&1)
mkdir -p "$AOSP/other"
st sid-off "$AOSP/other" --session sid-off
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: skip (not a linked worktree) $AOSP/other" ]; then
  ok "disabled ancestor no longer triggers warning"; else bad "disabled ancestor rc=$rc $out $err"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
