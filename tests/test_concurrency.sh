#!/usr/bin/env bash
# Test concurrent bootstraps. CTX_INIT_BARRIER holds every run before the ctx-init lock so they all race.
#
# Usage  tests/test_concurrency.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID CTX_INIT_BARRIER
export HOME=$S/home
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

W=$Z_AGENT_CONTEXT/workspaces
HOST=$(hostname)
mkdir -p "$HOME"
git init -q -b main "$Z_AGENT_CONTEXT" && git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
fm() { sed -n "s/^$2: //p" "$1" | head -1; }
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
leftovers() { find "$Z_AGENT_CONTEXT/.git" -maxdepth 1 -name 'ctx-init.*' -type d; }
junk() { find "$1" -name '_template_*'; grep -rlF '{{' "$1"; find "$1" -name '*.md' -size 0; }
ws_json_is() {
  python3 -c 'import json, sys; sys.exit(json.load(open(sys.argv[1])) != {"path": sys.argv[2], "main_branch": sys.argv[3]})' "$@"
}
# Run ctx-init in the background (start <id> <dir> [args...]) with output in $S/out.<id> and exit code in $S/rc.<id>.
start() {
  local id=$1 d=$2
  shift 2
  (cd "$d" && "$BIN/ctx-init" "$@" >"$S/out.$id" 2>&1; echo $? >"$S/rc.$id") &
}
barrier() { mkdir "$S/bar.$2"; export CTX_INIT_BARRIER="$1:$S/bar.$2"; }
arrived() { ls "$S/bar.$1" | wc -l | tr -d ' '; }
rcs() { local id r=""; for id in "$@"; do r="$r$(cat "$S/rc.$id")"; done; printf '%s' "$r"; }

# First starts in n new worktrees of a repo without a workspace. Every context keeps its own values.
race_new_ws() {
  local tag=$1 n=$2 i h errs=""
  git init -q -b main "$HOME/$tag" && git -C "$HOME/$tag" commit -q --allow-empty -m init
  for i in $(seq 1 "$n"); do git -C "$HOME/$tag" worktree add -q -b "b$i" "$HOME/wt-$tag/b$i"; done
  barrier "$n" "$tag"
  for i in $(seq 1 "$n"); do start "$tag$i" "$HOME/wt-$tag/b$i"; done
  wait
  unset CTX_INIT_BARRIER
  [ "$(arrived "$tag")" = "$n" ] || errs="$errs arrived=$(arrived "$tag")"
  for i in $(seq 1 "$n"); do
    h=$W/$tag/b$i/HANDOFF.md
    [ "$(cat "$S/rc.$tag$i")" = 0 ] || errs="$errs rc$i: $(cat "$S/out.$tag$i")"
    [ "$(fm "$h" branch_dir)" = "b$i" ] && [ "$(fm "$h" branch)" = "b$i" ] \
      && grep -qxF "  - $HOST: ~/wt-$tag/b$i" "$h" || errs="$errs handoff$i($(fm "$h" branch))"
    [ "$(readlink "$HOME/wt-$tag/b$i/.agent-context")" = "$W/$tag/b$i" ] || errs="$errs link$i"
    [ -n "$(git -C "$Z_AGENT_CONTEXT" ls-files -- "workspaces/$tag/b$i/HANDOFF.md")" ] || errs="$errs commit$i"
  done
  [ ! -e "$W/$tag-2" ] || errs="$errs split-workspace"
  [ -z "$(junk "$W/$tag")" ] || errs="$errs junk: $(junk "$W/$tag")"
  ws_json_is "$W/$tag/workspace.json" "~/$tag" main && [ "$(head -1 "$W/$tag/AGENTS.md")" = "# $tag" ] \
    || errs="$errs workspace-files"
  [ -z "$(data_status)" ] || errs="$errs uncommitted: $(data_status)"
  [ -z "$(leftovers)" ] || errs="$errs leftovers"
  if [ -z "$errs" ]; then
    ok "$n concurrent first starts in a new workspace keep their own contexts"; else bad "$n new-workspace starts:$errs"; fi
}
race_new_ws fan 4
race_new_ws fanb 6

# Two starts in one new checkout. The later run reuses what the first one created and linked.
git -C "$HOME/fan" worktree add -q -b same "$HOME/wt-fan/same"
barrier 2 same
start same1 "$HOME/wt-fan/same"
start same2 "$HOME/wt-fan/same"
wait
unset CTX_INIT_BARRIER
if [ "$(rcs same1 same2)" = 00 ] && [ "$(arrived same)" = 2 ] && [ "$(fm "$W/fan/same/HANDOFF.md" branch)" = same ] \
   && [ "$(readlink "$HOME/wt-fan/same/.agent-context")" = "$W/fan/same" ] && [ -z "$(junk "$W/fan/same")" ] \
   && [ -z "$(data_status)" ] && [ -z "$(leftovers)" ]; then
  ok "two starts in one checkout share one context"
else
  bad "same checkout rc=$(rcs same1 same2) $(cat "$S/out.same1" "$S/out.same2") $(junk "$W/fan/same") $(data_status)"
fi

# Two checkouts with the same directory name. The loser writes nothing and asks for a rerun.
git -C "$HOME/fan" worktree add -q -b dupx "$HOME/x/dup"
git -C "$HOME/fan" worktree add -q -b dupy "$HOME/y/dup"
barrier 2 dup
start dupx "$HOME/x/dup"
start dupy "$HOME/y/dup"
wait
unset CTX_INIT_BARRIER
case "$(rcs dupx dupy)" in 01) win=x lose=y ;; 10) win=y lose=x ;; *) win="" lose=x ;; esac
if [ -n "$win" ] && [ "$(arrived dup)" = 2 ] && grep -q 'created by another session' "$S/out.dup$lose" \
   && [ "$(fm "$W/fan/dup/HANDOFF.md" branch)" = "dup$win" ] && [ ! -L "$HOME/$lose/dup/.agent-context" ] \
   && [ -z "$(junk "$W/fan/dup")" ] && [ -z "$(data_status)" ] && [ -z "$(leftovers)" ]; then
  ok "same-name checkouts racing leave one context and a rerun prompt"
else
  bad "same name rc=$(rcs dupx dupy) $(cat "$S/out.dupx" "$S/out.dupy") $(junk "$W/fan/dup") $(data_status)"
fi

# Two repos whose paths map to one workspace name (~/a-b, ~/a/b). The loser stops, and its rerun takes a-b-2.
mkdir -p "$HOME/a"
for r in a-b a/b; do git init -q -b main "$HOME/$r" && git -C "$HOME/$r" commit -q --allow-empty -m init; done
git -C "$HOME/a-b" worktree add -q -b w1 "$HOME/wt-ab/w1"
git -C "$HOME/a/b" worktree add -q -b w2 "$HOME/wt-ab/w2"
barrier 2 ab
start ab1 "$HOME/wt-ab/w1"
start ab2 "$HOME/wt-ab/w2"
wait
unset CTX_INIT_BARRIER
case "$(rcs ab1 ab2)" in 01) lose=2 lp="~/a/b" wp="~/a-b" ;; 10) lose=1 lp="~/a-b" wp="~/a/b" ;; *) lose="" ;; esac
nolink="" rerun=""
if [ -n "$lose" ]; then
  [ -L "$HOME/wt-ab/w$lose/.agent-context" ] || nolink=1
  rerun=$(cd "$HOME/wt-ab/w$lose" && "$BIN/ctx-init" 2>&1)
fi
if [ -n "$lose" ] && [ -n "$nolink" ] && [ "$(arrived ab)" = 2 ] && grep -q 'created for another path' "$S/out.ab$lose" \
   && ws_json_is "$W/a-b/workspace.json" "$wp" main && ws_json_is "$W/a-b-2/workspace.json" "$lp" main \
   && [ "$(readlink "$HOME/wt-ab/w$lose/.agent-context")" = "$W/a-b-2/w$lose" ] \
   && [ -z "$(data_status)" ] && [ -z "$(leftovers)" ]; then
  ok "a workspace name taken by another repo mid-race stops the loser, and its rerun uses a-b-2"
else
  bad "colliding names rc=$(rcs ab1 ab2) $(cat "$S/out.ab1" "$S/out.ab2") rerun=$rerun $(data_status)"
fi

# A run stopped by SIGTERM (the hook timeout) after preparing leaves nothing behind.
git init -q -b main "$HOME/term" && git -C "$HOME/term" commit -q --allow-empty -m init
git -C "$HOME/term" worktree add -q -b t "$HOME/wt-term/t"
barrier 2 term
start term "$HOME/wt-term/t"
unset CTX_INIT_BARRIER
for _ in $(seq 600); do [ -z "$(ls "$S/bar.term")" ] || break; sleep 0.05; done
pid=$(ls "$S/bar.term")
held=$(leftovers)
[ -z "$pid" ] || kill -TERM "$pid"
wait
if [ -n "$pid" ] && [ -n "$held" ] && [ "$(cat "$S/rc.term")" != 0 ] && [ -z "$(leftovers)" ] \
   && [ ! -e "$W/term" ] && [ ! -L "$HOME/wt-term/t/.agent-context" ] && [ -z "$(data_status)" ]; then
  ok "SIGTERM before the move removes the temp dir and writes nothing"
else
  bad "sigterm pid=$pid held=$held rc=$(cat "$S/rc.term") $(cat "$S/out.term") $(leftovers) $(data_status)"
fi

# Dir mode on a new workspace with two topics, one of them requested twice.
mkdir -p "$HOME/notes"
barrier 3 notes
start t1 "$HOME/notes" --on --topic t1
start t2a "$HOME/notes" --on --topic t2
start t2b "$HOME/notes" --on --topic t2
wait
unset CTX_INIT_BARRIER
T2OUT=$(cat "$S/out.t2a" "$S/out.t2b")
if [ "$(rcs t1 t2a t2b)" = 000 ] && [ "$(arrived notes)" = 3 ] && grep -q '(new topic)' "$S/out.t1" \
   && [ "$(grep -c '(new topic)' <<<"$T2OUT")" = 1 ] && [ "$(grep -c '(joined existing topic)' <<<"$T2OUT")" = 1 ] \
   && [ "$(fm "$W/notes/t1/HANDOFF.md" topic)" = t1 ] && [ "$(fm "$W/notes/t2/HANDOFF.md" topic)" = t2 ] \
   && ! grep -q '^branch' "$W/notes/t1/HANDOFF.md" "$W/notes/t2/HANDOFF.md" \
   && [ "$(readlink "$HOME/notes/.agent-context")" = "$W/notes" ] && [ ! -e "$W/notes-2" ] \
   && [ -z "$(junk "$W/notes")" ] && [ -z "$(data_status)" ] && [ -z "$(leftovers)" ]; then
  ok "concurrent dir-mode topics on a new workspace create or join cleanly"
else
  bad "dir mode rc=$(rcs t1 t2a t2b) $(cat "$S/out.t1") $T2OUT $(junk "$W/notes") $(data_status)"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
