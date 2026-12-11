#!/usr/bin/env bash
# Test dir-mode ctx-start and ctx-session (topic picker, auto-binding, rebinding, duplicate IDs, budget).
#
# Usage  tests/test_dir_start.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
PROTO="$(cd "$BIN/.." && pwd -P)/rules/attached/agent_context.md"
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
  err=$(grep -v '^ctx: .* overridden by Z_AGENT_' "$S/err" || true)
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
NT=$HOME/.local/state/z-agent/no-topic
cp "$HM" "$S/hm.before"
st sid-a "$N" --session sid-a
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose a topic (notes, this session is not bound to a topic)" ] \
   && grep -q '^  main  ' <<<"$out" \
   && grep -qxF "      To proceed without a topic, run $START --session sid-a --no-topic." <<<"$out" \
   && ! grep -q '^Status line: ' <<<"$out" \
   && cmp -s "$HM" "$S/hm.before"; then
  ok "single topic asks instead of binding"; else bad "single ask rc=$rc $out $err"; fi

# --no-topic
st sid-a "$N" --session sid-a --no-topic
rc1=$rc; o1=$out
st sid-a "$N" --session sid-a
rc2=$rc; o2=$out
s=$(ag sid-a "$N" ctx-status); rcs=$?
v=$(ag sid-a "$N" ctx-save --topic main "x"); rcv=$?
st - "$N" --no-topic
if [ $rc1 -eq 0 ] && [ "$(first "$o1")" = "ctx-start: skip (no topic for this session) $N" ] \
   && grep -qxF 'Status line: z-agent: off (supersedes any earlier [z-agent turn] line for this turn)' <<<"$o1" \
   && [ -f "$NT/sid-a" ] \
   && [ $rc2 -eq 0 ] && [ "$o2" = "ctx-start: skip (no topic for this session) $N" ] \
   && [ $rcs -ne 0 ] && grep -q 'session sid-a chose to proceed without a topic' <<<"$s" \
   && [ $rcv -ne 0 ] && grep -q 'session sid-a chose to proceed without a topic' <<<"$v" \
   && [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: skip (no topic for this session) $N" ] \
   && grep -q '^No session ID, so nothing was recorded' <<<"$out" \
   && grep -qxF 'Status line: z-agent: off (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
   && [ "$(ls "$NT")" = sid-a ] \
   && cmp -s "$HM" "$S/hm.before"; then
  ok "--no-topic skips this and later starts, and other ctx-* commands stop without writing"
else bad "no-topic rc=$rc1/$rc2/$rcs/$rcv/$rc [$o1] [$o2] [$s] [$v] [$out] [$(ls "$NT")]"; fi
st sid-z "$N" --session sid-z --no-topic --topic main
if [ $rc -ne 0 ] && grep -qF -- '--no-topic cannot be combined with --topic' <<<"$err" && [ ! -e "$NT/sid-z" ]; then
  ok "rejects --no-topic with --topic"; else bad "no-topic + topic rc=$rc $out $err"; fi
st env-b "$N" --session sid-r --no-topic
s=$(ag env-b "$N" ctx-status); rcs=$?
st env-b "$N" --session sid-r --topic main
rc1=$rc; o1=$out
set_sessions "$HM" 'sessions: []'
if [ $rcs -ne 0 ] && grep -q 'session env-b chose to proceed without a topic' <<<"$s" \
   && [ $rc1 -eq 0 ] && [ "$(first "$o1")" = "ctx-start: notes/main" ] && [ ! -e "$NT/sid-r" ] && [ ! -e "$NT/env-b" ]; then
  ok "--no-topic also records a differing env session ID, and --topic clears both"
else bad "no-topic env rc=$rcs/$rc1 [$s] [$o1] [$(ls "$NT")]"; fi

st sid-a "$N" --session sid-a --topic main
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/main" ] && grep -qx 'ctx-session: sid-a added (topic main)' <<<"$out" \
   && [ "$(ids "$HM")" = "sid-a" ] && grep -qF "1. $W/notes/main/HANDOFF.md (" <<<"$out" \
   && grep -qF "$Z_AGENT_STRATEGY/STRATEGY.md" <<<"$out" && [ "$(topic_of "$out")" = main ] \
   && grep -q '^--- workspace AGENTS.md' <<<"$out" && grep -qF -- 'Pass --topic main to ctx-*' <<<"$out" \
   && grep -qxF 'Status line: z-agent: on notes/main (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
   && [ ! -e "$NT/sid-a" ]; then
  ok "--topic clears --no-topic, binds, and prints HANDOFF, strategy, workspace, and status"; else bad "single topic rc=$rc $out $err"; fi
n=$(footer_bytes "$out"); real=$(wc -c <"$S/out" | tr -d ' ')
if [ -n "$n" ] && [ "$n" = "$real" ]; then
  ok "footer byte count matches actual output ($real)"; else bad "byte count shown=[$n] real=$real"; fi

st sid-a "$N" --session sid-a
if [ $rc -eq 0 ] && grep -qx 'ctx-session: sid-a already present (topic main)' <<<"$out" && [ "$(ids "$HM")" = "sid-a" ]; then
  ok "repeat start keeps binding idempotent"; else bad "repeat start rc=$rc $out $err"; fi

st sid-e "$N" --topic main
if [ $rc -eq 0 ] && grep -qx 'ctx-session: sid-e added (topic main)' <<<"$out" && [ "$(ids "$HM")" = "sid-a sid-e" ]; then
  ok "uses env session ID when --session is omitted"; else bad "env ID rc=$rc $out $err"; fi

st - "$N" --topic main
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
   && [ "$(sed -n '/^--- Files to read/,/^$/p' <<<"$out" | grep '^[0-9]')" = "1. $PROTO (agent-context protocol, follow its Choice Prompts section)" ] && ! grep -qF "$Z_AGENT_STRATEGY/STRATEGY.md" <<<"$out"; then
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
mkdir -p "$W/notes/b/history" "$W/notes/b/workfiles"
printf '# 2026-11-21 — note\n' > "$W/notes/b/history/2026-11-21-note.md"
printf 'obj\n' > "$W/notes/b/workfiles/scratch.o"
cp "$HM" "$S/hm.before"; cp "$HB" "$S/hb.before"
st sid-n "$N" --session sid-n --topic main
n=$(footer_bytes "$out"); real=$(wc -c <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm switching topic (notes, b -> main)" ] \
   && grep -qxF 'Session ID sid-n is already bound to topic b. Nothing was written.' <<<"$out" \
   && grep -qxF 'Uncommitted changes in b (2 files):' <<<"$out" \
   && grep -qF 'HANDOFF.md' <<<"$out" && grep -qF 'history/2026-11-21-note.md' <<<"$out" \
   && ! grep -qF 'scratch.o' <<<"$out" && ! grep -qF 'c/HANDOFF.md' <<<"$out" \
   && grep -qF "$SAVE --topic b \"<summary>\"" <<<"$out" \
   && grep -qF "$START --session sid-n --topic main --rebind" <<<"$out" \
   && grep -qF 'No : keep topic b' <<<"$out" \
   && [ "$(sed -n '/^--- Files to read/,/^$/p' <<<"$out" | grep '^[0-9]')" = "1. $PROTO (agent-context protocol, follow its Choice Prompts section)" ] \
   && ! grep -q '^Status line: ' <<<"$out" \
   && [ -n "$n" ] && [ "$n" = "$real" ] \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before" \
   && [ ! -e "$(spill_file notes workspace sid-n)" ]; then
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
   && [ "$(sed -n '/^--- Files to read/,/^$/p' <<<"$out" | grep '^[0-9]')" = "1. $PROTO (agent-context protocol, follow its Choice Prompts section)" ] \
   && cmp -s "$HM" "$S/hm.before" && cmp -s "$HB" "$S/hb.before"; then
  ok "switching from clean topic ignores dirty sibling topic and omits save step"; else bad "rebind clean rc=$rc $out $err"; fi

rest_of "$HB" > "$S/hb.rest"
st sid-n "$N" --session sid-n --topic main --rebind
s=$(ag sid-n "$N" ctx-status); rcs=$?
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: notes/main" ] \
   && grep -qx 'ctx-session: sid-n added (topic main), removed from topic b' <<<"$out" \
   && [ "$(ids "$HM")" = "sid-a sid-n" ] && [ "$(ids "$HB")" = "" ] && grep -qx 'sessions: \[\]' "$HB" \
   && [ "$(rest_of "$HB")" = "$(cat "$S/hb.rest")" ] && [ $rcs -eq 0 ] && [ "$(topic_of "$s")" = main ] \
   && grep -qxF 'Status line: z-agent: on notes/main (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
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
if [ $rc1 -ne 0 ] && grep -q 'topic nope does not exist' <<<"$e1" && [ $rc -ne 0 ] && grep -q 'topic name must start with' <<<"$err" \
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
SPILL=$HOME/.local/state/z-agent/spill
PGW=$(spill_file notes workspace sid-q)
PGW2=$(spill_file notes workspace sid-r)
st sid-q "$N" --session sid-q
bytes=$(wc -c <"$S/out" | tr -d ' '); lines=$(wc -l <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$bytes" -le 9000 ] && [ "$lines" -le 240 ] && grep -qF "1. $PGW (" <<<"$out" \
   && grep -q '^  main  ' <<<"$out" && ! grep -q 'line 150' <<<"$out" \
   && [ "$(cat "$PGW")" = "$(r "$N" ctx-workspace)" ] && [ -z "$(data_status)" ] \
   && [ ! -e "$W/notes/00_playground" ] && [ ! -e "$W/notes/workfiles" ]; then
  ok "topic picker enforces budget and spills workspace output ($bytes bytes, $lines lines)"
else bad "picker budget rc=$rc bytes=$bytes lines=$lines [$(data_status)] $(head -20 "$S/out")"; fi
st sid-r "$N" --session sid-r
if [ $rc -eq 0 ] && grep -qF "1. $PGW2 (" <<<"$out" && [ -f "$PGW" ] && [ -f "$PGW2" ]; then
  ok "concurrent sessions in workspace picker spill to separate session-suffixed files"
else bad "concurrent spill rc=$rc pgw=$(ls "$SPILL")"; fi
PGT=$(spill_file notes/main workspace sid-a)
st sid-a "$N" --session sid-a
bytes=$(wc -c <"$S/out" | tr -d ' '); lines=$(wc -l <"$S/out" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$bytes" -le 9000 ] && [ "$lines" -le 240 ] && grep -qF "$PGT" <<<"$out" && [ -f "$PGT" ] \
   && grep -qxF 'Status line: z-agent: on notes/main (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
   && grep -q '^--- promotion triggers ---$' <<<"$out"; then
  ok "bound session spills into state spill dir ($bytes bytes, $lines lines)"; else bad "bound budget rc=$rc bytes=$bytes lines=$lines $(head -20 "$S/out")"; fi
printf 'stale\n' > "$SPILL/ctx-start-workspace-old.txt"
touch -t 200001010000 "$SPILL/ctx-start-workspace-old.txt"
printf 'keep\n' > "$SPILL/user-note.txt"
cp "$S/ag.orig" "$AG"
st sid-q "$N" --session sid-q
if [ $rc -eq 0 ] && [ ! -e "$PGW" ] && [ -f "$PGW2" ] && [ ! -e "$SPILL/ctx-start-workspace-old.txt" ] \
   && [ -f "$SPILL/user-note.txt" ] \
   && grep -qx '# notes' <<<"$out" && [ "$(sed -n '/^--- Files to read/,/^$/p' <<<"$out" | grep '^[0-9]')" = "1. $PROTO (agent-context protocol, follow its Choice Prompts section)" ]; then
  ok "cleans up own and stale spill files while preserving other live session spills and user files"
else bad "restore inline rc=$rc ls=[$(ls "$SPILL")] $(cat "$S/out")"; fi
rm -f "$PGW2" "$PGT" "$SPILL/user-note.txt"

# No topics
N2=$HOME/notes2
mkdir -p "$N2"
on "$N2"
mv "$W/notes2/main" "$W/notes2/_archive/main"
st sid-q "$N2" --session sid-q
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: choose a topic (notes2, no topics exist)" ] && grep -qx '  (none)' <<<"$out" \
   && grep -qF '/z-ctx-on <topic>' <<<"$out" && grep -qF "$START --session sid-q --no-topic" <<<"$out"; then
  ok "empty topic list shows (none), /z-ctx-on hint, and --no-topic"; else bad "no topics rc=$rc $out $err"; fi

# Git checkout dir mode and worktree rejection
P=$HOME/dev/proj
git init -q -b main "$P" && mkdir -p "$P/src" && git -C "$P" commit -q --allow-empty -m init
on "$P/src"
st sid-p "$P/src" --session sid-p --topic main
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: dev-proj/main" ] && grep -qF "1. $W/dev-proj/main/HANDOFF.md (" <<<"$out" \
   && [ "$(ids "$W/dev-proj/main/HANDOFF.md")" = "sid-p" ]; then
  ok "git subdir binds to repo root topic"; else bad "git dir rc=$rc $out $err"; fi
git -C "$P" worktree add -q -b wt-x "$S/wt/wt-x" main
st sid-p "$S/wt/wt-x" --session sid-p --topic main
rc1=$rc; e1=$err
st sid-p "$S/wt/wt-x" --session sid-p --topic main --rebind
rc2=$rc; e2=$err
st sid-p "$S/wt/wt-x" --session sid-p --rebind
rc3=$rc; e3=$err
st sid-p "$S/wt/wt-x" --session sid-p --no-topic
if [ $rc1 -ne 0 ] && grep -q 'worktrees do not use topics' <<<"$e1" \
   && [ $rc2 -ne 0 ] && grep -q 'worktrees do not use topics' <<<"$e2" \
   && [ $rc3 -ne 0 ] && grep -qF -- '--rebind requires --topic' <<<"$e3" \
   && [ $rc -ne 0 ] && grep -qF 'worktrees do not use topics (--no-topic)' <<<"$err" \
   && [ ! -e "$S/wt/wt-x/.agent-context" ]; then
  ok "worktree ctx-start rejects --topic, --rebind, and --no-topic"; else bad "worktree --topic/--rebind/--no-topic rc=$rc1/$rc2/$rc3/$rc $e1 $e2 $e3 $err"; fi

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
st sid-w3 "$AOSP/pkgs/core/src" --session sid-w3 --topic main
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

# Interrupted dir-mode ctx-init --on (mv/ln/commit) finishes cleanly on rerun or ctx-start
DMK=$S/dmk
mkdir -p "$DMK/code" "$DMK/data" "$DMK/shim"
cp -R "$(dirname "$BIN")/bin" "$(dirname "$BIN")/_template_workspace" "$(dirname "$BIN")/_template_branch_lite" \
  "$(dirname "$BIN")/.githooks" "$DMK/code/"
git init -q -b main "$DMK/data" && git -C "$DMK/data" commit -q --allow-empty -m seed
ln -s "$DMK/data" "$DMK/code/.context"
mv "$DMK/code/.githooks/pre-commit" "$DMK/code/.githooks/pre-commit.real"
cat >"$DMK/code/.githooks/pre-commit" <<EOF
#!/bin/sh
if [ -f "$DMK/kill.commit" ]; then rm -f "$DMK/kill.commit"; kill -TERM 0; fi
exec "\$(dirname "\$0")/pre-commit.real" "\$@"
EOF
REAL_PY=$(python3 -c 'import sys; print(sys.executable)')
cat >"$DMK/shim/python3" <<EOF
#!/bin/sh
case "\$*" in *"/_ctx_links.py set "*)
  if [ -f "$DMK/kill.ln" ]; then
    read -r sig when <"$DMK/kill.ln"; rm -f "$DMK/kill.ln"
    [ "\$when" = before ] || "$REAL_PY" "\$@"
    kill -"\$sig" 0
  fi ;;
esac
exec "$REAL_PY" "\$@"
EOF
chmod +x "$DMK/code/.githooks/pre-commit" "$DMK/shim/python3"
dmk_bnd() { python3 "$DMK/code/bin/_ctx_links.py" get "$1" dir; }
kill_on() {
  local dir=$1 when=$2
  shift 2
  if [ "$when" = commit ]; then : >"$DMK/kill.commit"; else printf 'TERM %s\n' "$when" >"$DMK/kill.ln"; fi
  (cd "$dir" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY CTX_INIT_KILL_BIND="$DMK/kill.ln" PATH="$DMK/shim:$PATH" \
    "$REAL_PY" -c 'import subprocess, sys; p = subprocess.Popen(sys.argv[1:], start_new_session=True); sys.exit(p.wait())' \
    "$DMK/code/bin/ctx-init" --on "$@" >/dev/null 2>&1)
  krc=$?
}
dm_clean() { git -C "$DMK/data" status --porcelain -- "$1"; }

# Killed between mv and binding, then finished by rerunning ctx-init --on
DK1=$HOME/dk-mv
git init -q -b main "$DK1" && git -C "$DK1" commit -q --allow-empty -m init
kill_on "$DK1" before
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$DMK/kill.ln" ] && [ -z "$(dmk_bnd "$DK1")" ] && [ -d "$DMK/data/workspaces/dk-mv/main" ] && pre_ok=1
out=$(cd "$DK1" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY "$DMK/code/bin/ctx-init" --on 2>&1); rc=$?
if [ $pre_ok -eq 1 ] && [ $rc -eq 0 ] && [ "$(dmk_bnd "$DK1")" = "$DMK/data/workspaces/dk-mv" ] \
   && [ -z "$(dm_clean workspaces/dk-mv)" ] && [ -z "$(git -C "$DK1" status --porcelain)" ] \
   && [ ! -e "$DMK/data/.git/ctx-pending/dk-mv/main" ] \
   && git -C "$DMK/data" cat-file -e HEAD:workspaces/dk-mv/workspace.json \
   && git -C "$DMK/data" cat-file -e HEAD:workspaces/dk-mv/main/HANDOFF.md; then
  ok "dir-mode ctx-init --on killed between mv and binding is finished by rerun"
else bad "dk1 pre=$pre_ok krc=$krc rc=$rc out=[$out] st=[$(dm_clean workspaces/dk-mv)] git=[$(git -C "$DK1" status --porcelain)]"; fi

# Killed after binding before commit, then finished by ctx-start
DK2=$HOME/dk-ln
git init -q -b main "$DK2" && git -C "$DK2" commit -q --allow-empty -m init
kill_on "$DK2" after
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$DMK/kill.ln" ] && [ -n "$(dmk_bnd "$DK2")" ] && [ -n "$(dm_clean workspaces/dk-ln)" ] && pre_ok=1
out=$(cd "$DK2" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY "$DMK/code/bin/ctx-start" --session s-dk2 --topic main 2>&1); rc=$?
st2=$(dm_clean workspaces/dk-ln | grep -vxF " M workspaces/dk-ln/main/HANDOFF.md" || true)
if [ $pre_ok -eq 1 ] && [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: dk-ln/main" ] \
   && [ -z "$st2" ] && [ -z "$(git -C "$DK2" status --porcelain)" ] \
   && [ ! -e "$DMK/data/.git/ctx-pending/dk-ln/main" ] \
   && grep -qx '  - s-dk2' "$DMK/data/workspaces/dk-ln/main/HANDOFF.md" \
   && git -C "$DMK/data" cat-file -e HEAD:workspaces/dk-ln/workspace.json; then
  ok "dir-mode ctx-init --on killed after ln is finished by next ctx-start"
else bad "dk2 pre=$pre_ok krc=$krc rc=$rc st=[$st2] git=[$(git -C "$DK2" status --porcelain)] out=[$(head -5 <<<"$out")]"; fi

# Killed after git add during commit, then finished by rerunning ctx-init --on
DK3=$HOME/dk-add1
mkdir -p "$DK3"
kill_on "$DK3" commit
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$DMK/kill.commit" ] && git -C "$DMK/data" status --porcelain -- workspaces/dk-add1 | grep -q '^A' && pre_ok=1
out=$(cd "$DK3" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY "$DMK/code/bin/ctx-init" --on 2>&1); rc=$?
if [ $pre_ok -eq 1 ] && [ $rc -eq 0 ] && [ -z "$(dm_clean workspaces/dk-add1)" ] \
   && [ ! -e "$DMK/data/.git/ctx-pending/dk-add1/main" ] \
   && git -C "$DMK/data" cat-file -e HEAD:workspaces/dk-add1/workspace.json \
   && git -C "$DMK/data" cat-file -e HEAD:workspaces/dk-add1/main/HANDOFF.md; then
  ok "dir-mode ctx-init --on killed after git add is finished by rerun ctx-init --on"
else bad "dk3 pre=$pre_ok krc=$krc rc=$rc out=[$out] st=[$(dm_clean workspaces/dk-add1)]"; fi

# Killed after git add during commit, then finished by ctx-start
DK4=$HOME/dk-add2
mkdir -p "$DK4"
kill_on "$DK4" commit
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$DMK/kill.commit" ] && git -C "$DMK/data" status --porcelain -- workspaces/dk-add2 | grep -q '^A' && pre_ok=1
out=$(cd "$DK4" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY "$DMK/code/bin/ctx-start" --session s-dk4 --topic main 2>&1); rc=$?
st4=$(dm_clean workspaces/dk-add2 | grep -vxF " M workspaces/dk-add2/main/HANDOFF.md" || true)
if [ $pre_ok -eq 1 ] && [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: dk-add2/main" ] \
   && [ -z "$st4" ] && [ ! -e "$DMK/data/.git/ctx-pending/dk-add2/main" ] \
   && grep -qx '  - s-dk4' "$DMK/data/workspaces/dk-add2/main/HANDOFF.md" \
   && git -C "$DMK/data" cat-file -e HEAD:workspaces/dk-add2/workspace.json; then
  ok "dir-mode ctx-init --on killed after git add is finished by next ctx-start"
else bad "dk4 pre=$pre_ok krc=$krc rc=$rc st=[$st4] out=[$(head -5 <<<"$out")]"; fi

# Second topic killed after git add in existing workspace with dirty AGENTS.md
echo "pending ws edit" >> "$DMK/data/workspaces/dk-add1/AGENTS.md"
kill_on "$DK3" commit --topic b
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$DMK/kill.commit" ] && git -C "$DMK/data" status --porcelain -- workspaces/dk-add1/b | grep -q '^A' && pre_ok=1
out=$(cd "$DK3" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY "$DMK/code/bin/ctx-start" --session s-dk3b --topic b 2>&1); rc=$?
st5=$(dm_clean workspaces/dk-add1/b | grep -vxF " M workspaces/dk-add1/b/HANDOFF.md" || true)
st_ag=$(dm_clean workspaces/dk-add1/AGENTS.md)
if [ $pre_ok -eq 1 ] && [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: dk-add1/b" ] \
   && [ -z "$st5" ] && [ "$st_ag" = " M workspaces/dk-add1/AGENTS.md" ] \
   && [ ! -e "$DMK/data/.git/ctx-pending/dk-add1/b" ] \
   && grep -qx '  - s-dk3b' "$DMK/data/workspaces/dk-add1/b/HANDOFF.md"; then
  ok "dir-mode second topic killed after git add finishes via ctx-start --topic without sweeping AGENTS.md edit"
else bad "dk5 pre=$pre_ok krc=$krc rc=$rc st=[$st5] ag=[$st_ag] out=[$(head -5 <<<"$out")]"; fi

# Nested ctx-init --on --nested killed between mv and binding resumes on rerun
mkdir -p "$DK3/child"
kill_on "$DK3/child" before --nested
pre_ok=0
[ $krc -ne 0 ] && [ ! -e "$DMK/kill.ln" ] && [ -z "$(dmk_bnd "$DK3/child")" ] && [ -d "$DMK/data/workspaces/dk-add1-child/main" ] && pre_ok=1
out=$(cd "$DK3/child" && env -u Z_AGENT_CONTEXT -u Z_AGENT_STRATEGY "$DMK/code/bin/ctx-init" --on 2>&1); rc=$?
if [ $pre_ok -eq 1 ] && [ $rc -eq 0 ] && ! grep -q 'confirm nested workspace' <<<"$out" \
   && [ "$(dmk_bnd "$DK3/child")" = "$DMK/data/workspaces/dk-add1-child" ] \
   && [ -z "$(dm_clean workspaces/dk-add1-child)" ] \
   && [ ! -e "$DMK/data/.git/ctx-pending/dk-add1-child/main" ]; then
  ok "nested dir-mode ctx-init --on killed before ln resumes without re-prompting"
else bad "dk6 pre=$pre_ok krc=$krc rc=$rc out=[$out] st=[$(dm_clean workspaces/dk-add1-child)]"; fi

# --rebind commits both topic HANDOFFs in one commit.
RB="$HOME/rb"
mkdir -p "$RB"
on "$RB" --topic a && on "$RB" --topic b
r "$RB" ctx-session --topic a rb1 >/dev/null
out=$(r "$RB" ctx-session --topic b rb1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD | tr '\n' ' ')
if [ $rc -eq 0 ] && grep -qx 'ctx-session: rb1 added (topic b), removed from topic a' <<<"$out" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" log -1 --format=%s)" = "rb/b: session rb1" ] \
   && [ "$files" = "workspaces/rb/a/HANDOFF.md workspaces/rb/b/HANDOFF.md " ] \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/rb)" ]; then
  ok "moving a session ID commits both topic HANDOFFs together"
else bad "rebind commit rc=$rc out=[$out] files=[$files] $(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/rb)"; fi

# Expired --no-topic markers older than 30 days (CTX_NO_TOPIC_TTL) are swept automatically.
NTDIR="$HOME/.local/state/z-agent/no-topic"
mkdir -p "$NTDIR"
: > "$NTDIR/old-nt-1"
: > "$NTDIR/old-nt-2"
: > "$NTDIR/fresh-nt"
python3 - "$NTDIR/old-nt-1" "$NTDIR/old-nt-2" <<'PY'
import os, sys, time
old = time.time() - (31 * 86400)
for p in sys.argv[1:]:
    os.utime(p, (old, old))
PY
(cd "$N" && "$BIN/ctx-start" --session sid-nt-sweep --no-topic >/dev/null 2>&1)
sweep1_ok=0
[ ! -e "$NTDIR/old-nt-1" ] && [ ! -e "$NTDIR/old-nt-2" ] && [ -e "$NTDIR/fresh-nt" ] && [ -e "$NTDIR/sid-nt-sweep" ] && sweep1_ok=1
: > "$NTDIR/old-nt-3"
python3 - "$NTDIR/old-nt-3" <<'PY'
import os, sys, time
old = time.time() - (31 * 86400)
os.utime(sys.argv[1], (old, old))
PY
(cd "$N" && "$BIN/ctx-start" --session sid-nt-normal --topic main >/dev/null 2>&1)
if [ $sweep1_ok -eq 1 ] && [ ! -e "$NTDIR/old-nt-3" ] && [ -e "$NTDIR/fresh-nt" ]; then
  ok "expired --no-topic markers older than 30 days are swept on --no-topic and normal ctx-start"
else
  bad "no-topic sweep s1=$sweep1_ok ls=[$(ls "$NTDIR" 2>/dev/null | tr '\n' ' ')]"
fi

# Normalized --topic in ctx-start and ctx-session
NTN="$HOME/norm-start"
mkdir -p "$NTN"
on "$NTN" --topic 't/nodelete'
on "$NTN" --topic 'a/b'
st sid-ns "$NTN" --session sid-ns --topic 't/nodelete'
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: norm-start/t-nodelete" ] \
   && grep -qF 'Topic for this session: t-nodelete. Pass --topic t-nodelete to ctx-*' <<<"$out" \
   && grep -qxF 'Status line: z-agent: on norm-start/t-nodelete (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
   && [ "$(ids "$W/norm-start/t-nodelete/HANDOFF.md")" = "sid-ns" ]; then
  ok "ctx-start normalizes --topic when binding"; else bad "norm start bind rc=$rc $out $err"; fi
st sid-ns "$NTN" --session sid-ns --topic 't / nodelete'
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: norm-start/t-nodelete" ] \
   && ! grep -q 'confirm switching topic' <<<"$out"; then
  ok "ctx-start treats equivalent normalized --topic as the same bound topic"; else bad "norm start same rc=$rc $out $err"; fi
st sid-ns "$NTN" --session sid-ns --topic 'a / b'
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm switching topic (norm-start, t-nodelete -> a-b)" ] \
   && grep -qF -- '--topic a-b --rebind' <<<"$out"; then
  ok "ctx-start rebind prompt uses normalized topic name"; else bad "norm start rebind rc=$rc $out $err"; fi
out=$(r "$NTN" ctx-session --topic 't/nodelete' sid-ns2); rc=$?
if [ $rc -eq 0 ] && grep -qx 'ctx-session: sid-ns2 added (topic t-nodelete)' <<<"$out" \
   && grep -q 'sid-ns2' "$W/norm-start/t-nodelete/HANDOFF.md"; then
  ok "ctx-session normalizes --topic"; else bad "norm session rc=$rc $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
