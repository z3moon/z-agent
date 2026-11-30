#!/usr/bin/env bash
# Test concurrent bootstraps and HANDOFF edits. CTX_INIT_BARRIER and CTX_HANDOFF_BARRIER make every run race.
#
# Usage  tests/test_concurrency.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID CTX_INIT_BARRIER CTX_HANDOFF_BARRIER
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
junk() {
  find "$1" -name '_template_*'
  grep -rlF '{{' "$1"
  find "$1" -name '*.md' -size 0
  find "$1" -mindepth 1 -type d -name ws
  local d
  for d in "$1" "$1"/*; do
    [ ! -f "$d/workspace.json" ] && [ -d "$d/${d##*/}" ] && printf '%s\n' "$d/${d##*/}"
  done
  return 0
}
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
hbarrier() { mkdir "$S/bar.$2"; export CTX_HANDOFF_BARRIER="$1:$S/bar.$2"; }
# Like start, for any script (bg <id> <dir> <script> [args...]).
bg() {
  local id=$1 d=$2 s=$3
  shift 3
  (cd "$d" && "$BIN/$s" "$@" >"$S/out.$id" 2>&1; echo $? >"$S/rc.$id") &
}
tmps() { find "$W" -name '*.tmp'; }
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
    [ "$(python3 "$BIN/_ctx_links.py" get "$HOME/wt-$tag/b$i" worktree)" = "$W/$tag/b$i" ] || errs="$errs link$i"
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
   && [ "$(python3 "$BIN/_ctx_links.py" get "$HOME/wt-fan/same" worktree)" = "$W/fan/same" ] && [ -z "$(junk "$W/fan/same")" ] \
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
   && [ "$(fm "$W/fan/dup/HANDOFF.md" branch)" = "dup$win" ] && [ -z "$(python3 "$BIN/_ctx_links.py" get "$HOME/$lose/dup" worktree)" ] \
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
  [ -n "$(python3 "$BIN/_ctx_links.py" get "$HOME/wt-ab/w$lose" worktree)" ] || nolink=1
  rerun=$(cd "$HOME/wt-ab/w$lose" && "$BIN/ctx-init" 2>&1)
fi
if [ -n "$lose" ] && [ -n "$nolink" ] && [ "$(arrived ab)" = 2 ] && grep -q 'created for another path' "$S/out.ab$lose" \
   && ws_json_is "$W/a-b/workspace.json" "$wp" main && ws_json_is "$W/a-b-2/workspace.json" "$lp" main \
   && [ "$(python3 "$BIN/_ctx_links.py" get "$HOME/wt-ab/w$lose" worktree)" = "$W/a-b-2/w$lose" ] \
   && [ -z "$(junk "$W/a-b")" ] && [ -z "$(junk "$W/a-b-2")" ] \
   && [ -z "$(data_status)" ] && [ -z "$(leftovers)" ]; then
  ok "a workspace name taken by another repo mid-race stops the loser, and its rerun uses a-b-2"
else
  bad "colliding names rc=$(rcs ab1 ab2) $(cat "$S/out.ab1" "$S/out.ab2") rerun=$rerun $(junk "$W/a-b") $(data_status)"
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
clean_after_term=""
if [ -n "$pid" ] && [ -n "$held" ] && [ "$(cat "$S/rc.term")" != 0 ] && [ -z "$(leftovers)" ] \
   && [ ! -e "$W/term" ] && [ -z "$(python3 "$BIN/_ctx_links.py" get "$HOME/wt-term/t" worktree)" ] && [ -z "$(data_status)" ]; then
  clean_after_term=1
fi
(cd "$HOME/wt-term/t" && "$BIN/ctx-init") >"$S/out.term2" 2>&1; rt=$?
if [ -n "$clean_after_term" ] && [ $rt -eq 0 ] && [ "$(fm "$W/term/t/HANDOFF.md" branch)" = t ] \
   && [ "$(python3 "$BIN/_ctx_links.py" get "$HOME/wt-term/t" worktree)" = "$W/term/t" ] \
   && [ -z "$(junk "$W/term")" ] && [ -z "$(data_status)" ] && [ -z "$(leftovers)" ]; then
  ok "SIGTERM before the move removes the temp dir, releases the lock, and writes nothing"
else
  bad "sigterm pid=$pid held=$held rc=$(cat "$S/rc.term") clean=$clean_after_term rc2=$rt $(cat "$S/out.term" "$S/out.term2") $(leftovers) $(data_status)"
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
   && [ "$(python3 "$BIN/_ctx_links.py" get "$HOME/notes" dir)" = "$W/notes" ] && [ ! -e "$W/notes-2" ] \
   && [ -z "$(junk "$W/notes")" ] && [ -z "$(data_status)" ] && [ -z "$(leftovers)" ]; then
  ok "concurrent dir-mode topics on a new workspace create or join cleanly"
else
  bad "dir mode rc=$(rcs t1 t2a t2b) $(cat "$S/out.t1") $T2OUT $(junk "$W/notes") $(data_status)"
fi

# Session IDs registered at once in one context. CTX_HANDOFF_BARRIER holds each run before it writes
# until every run has reached the lock, so without the lock all of them would write from one copy
# and leave at most two IDs. With it, the newest 5 remain and are committed.
git init -q -b main "$HOME/ses" && git -C "$HOME/ses" commit -q --allow-empty -m init
git -C "$HOME/ses" worktree add -q -b s "$HOME/wt-ses/s"
(cd "$HOME/wt-ses/s" && "$BIN/ctx-init" && "$BIN/ctx-session" seed) >/dev/null 2>&1
H=$W/ses/s/HANDOFF.md
stray() { data_status; tmps; }
ids() { sed -n 's/^  - \([ps][a-z]*[0-9]*\)$/\1/p' "$H" | tr '\n' ' '; }
nonids() { grep -v '^  - ' "$1"; }
cp "$H" "$S/h.ses"
hbarrier 16 ses
for i in $(seq 1 16); do bg "p$i" "$HOME/wt-ses/s" ctx-session "p$i"; done
wait
unset CTX_HANDOFF_BARRIER
errs=""
[ "$(arrived ses)" = 16 ] || errs="$errs arrived=$(arrived ses)"
for i in $(seq 1 16); do
  [ "$(cat "$S/rc.p$i")" = 0 ] && grep -qx "ctx-session: p$i added" "$S/out.p$i" || errs="$errs p$i: $(tail -1 "$S/out.p$i")"
done
[ "$(grep -cx '  - p[0-9]*' "$H")" = 5 ] && [ "$(grep -x '  - p[0-9]*' "$H" | sort -u | wc -l | tr -d ' ')" = 5 ] \
  || errs="$errs ids=[$(ids)]"
[ "$(nonids "$H")" = "$(nonids "$S/h.ses")" ] || errs="$errs body-changed"
[ -z "$(stray)" ] || errs="$errs stray: $(stray)"
if [ -z "$errs" ]; then ok "16 concurrent ctx-session runs keep the newest 5 IDs, commit them, and leave the rest of HANDOFF"; else bad "16 ctx-session runs:$errs"; fi

# The same through ctx-start, as parallel SessionStart hooks run it.
hbarrier 6 st
for i in $(seq 1 6); do bg "st$i" "$HOME/wt-ses/s" ctx-start --session "st$i"; done
wait
unset CTX_HANDOFF_BARRIER
errs=""
[ "$(arrived st)" = 6 ] || errs="$errs arrived=$(arrived st)"
for i in $(seq 1 6); do
  [ "$(cat "$S/rc.st$i")" = 0 ] && grep -qx "ctx-session: st$i added" "$S/out.st$i" \
    || errs="$errs st$i: $(grep -m1 'Error\|ctx-session' "$S/out.st$i")"
done
[ "$(grep -cx '  - st[0-9]' "$H")" = 5 ] && ! grep -qx '  - p[0-9]*' "$H" || errs="$errs ids=[$(ids)]"
[ -z "$(stray)" ] || errs="$errs stray: $(stray)"
if [ -z "$errs" ]; then ok "6 concurrent ctx-start runs register every session"; else bad "6 ctx-start runs:$errs"; fi

# ctx-save stamps `updated` while a session registers, and both edits survive.
sed 's/^updated: .*/updated: 2000-01-01/' "$H" >"$S/h.edit" && cat "$S/h.edit" >"$H"
hbarrier 2 fm
bg fm1 "$HOME/wt-ses/s" ctx-session fm1
bg save "$HOME/wt-ses/s" ctx-save stamp
wait
unset CTX_HANDOFF_BARRIER
if [ "$(rcs fm1 save)" = 00 ] && [ "$(arrived fm)" = 2 ] && grep -qx '  - fm1' "$H" \
   && [ "$(fm "$H" updated)" = "$(date +%F)" ] && [ -z "$(stray)" ]; then
  ok "ctx-save stamping updated: and a concurrent ctx-session keep both edits"
else
  bad "stamp vs session rc=$(rcs fm1 save) arrived=$(arrived fm) updated=$(fm "$H" updated) $(cat "$S/out.fm1" "$S/out.save") $(stray)"
fi

# Two dir-mode sessions moving their IDs to each other's topic at once. Each ID ends up only in its new topic.
mkdir -p "$HOME/dm"
(cd "$HOME/dm" && "$BIN/ctx-init" --on --topic a && "$BIN/ctx-init" --on --topic b \
  && "$BIN/ctx-session" --topic b x && "$BIN/ctx-session" --topic a y) >/dev/null 2>&1
hbarrier 2 dm
bg mx "$HOME/dm" ctx-session --topic a x
bg my "$HOME/dm" ctx-session --topic b y
wait
unset CTX_HANDOFF_BARRIER
HA=$W/dm/a/HANDOFF.md HB=$W/dm/b/HANDOFF.md
if [ "$(rcs mx my)" = 00 ] && [ "$(arrived dm)" = 2 ] \
   && grep -qx 'ctx-session: x added (topic a), removed from topic b' "$S/out.mx" \
   && grep -qx 'ctx-session: y added (topic b), removed from topic a' "$S/out.my" \
   && grep -qx '  - x' "$HA" && ! grep -q '^  - y' "$HA" && grep -qx '  - y' "$HB" && ! grep -q '^  - x' "$HB" \
   && [ -z "$(tmps)" ]; then
  ok "concurrent dir-mode ID moves leave each ID in its new topic only"
else
  bad "dir-mode moves rc=$(rcs mx my) arrived=$(arrived dm) $(cat "$S/out.mx" "$S/out.my") a: $(sed -n '/^sessions:/,/^---$/p' "$HA") b: $(sed -n '/^sessions:/,/^---$/p' "$HB") $(tmps)"
fi

# A ctx-session killed between writing its temp file and the rename, as the hook timeout can, leaves
# HANDOFF.md.<pid>.tmp. The next locked write removes it before any ctx-save could commit it.
hbarrier 2 kill
bg k1 "$HOME/wt-ses/s" ctx-session k1
for _ in $(seq 600); do [ -z "$(tmps)" ] || break; sleep 0.05; done
held=$(tmps)
pid=$(ls "$S/bar.kill")
[ -z "$pid" ] || kill -TERM "$pid"
wait
unset CTX_HANDOFF_BARRIER
(cd "$HOME/wt-ses/s" && "$BIN/ctx-session" k2 && "$BIN/ctx-save" after-kill) >"$S/out.k2" 2>&1; rk=$?
if [ -n "$held" ] && [ -n "$pid" ] && [ "$(cat "$S/rc.k1")" != 0 ] && [ $rk -eq 0 ] && [ -z "$(tmps)" ] \
   && grep -qx '  - k2' "$H" && ! grep -qx '  - k1' "$H" \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/ses)" ]; then
  ok "a temp file left by a HANDOFF writer killed before its rename is removed by the next write"
else
  bad "killed writer held=[$held] pid=$pid rc=$(cat "$S/rc.k1") rc2=$rk $(cat "$S/out.k2") left=[$(tmps)] $(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/ses)"
fi

# SIGKILL inside git commit leaves index.lock + next-index-*.lock. Another session recovers it safely,
# while foreign or still-live index.lock files are never removed.
LK=$S/lktest
mkdir -p "$LK/code" "$LK/data"
cp -R "$(dirname "$BIN")/bin" "$(dirname "$BIN")/_template_workspace" "$(dirname "$BIN")/_template_branch_lite" \
  "$(dirname "$BIN")/.githooks" "$LK/code/"
git init -q -b main "$LK/data" && git -C "$LK/data" commit -q --allow-empty -m seed
ln -s "$LK/data" "$LK/code/.context"
mv "$LK/code/.githooks/pre-commit" "$LK/code/.githooks/pre-commit.real"
cat >"$LK/code/.githooks/pre-commit" <<EOF
#!/bin/sh
if [ -f "$LK/kill.sigkill" ]; then rm -f "$LK/kill.sigkill"; kill -KILL 0; fi
exec "\$(dirname "\$0")/pre-commit.real" "\$@"
EOF
chmod +x "$LK/code/.githooks/pre-commit"
git init -q -b main "$HOME/lkr" && git -C "$HOME/lkr" commit -q --allow-empty -m init
git -C "$HOME/lkr" worktree add -q -b wa "$HOME/wt-lkr/wa" main
git -C "$HOME/lkr" worktree add -q -b wb "$HOME/wt-lkr/wb" main
(cd "$HOME/wt-lkr/wa" && env -u Z_AGENT_CONTEXT "$LK/code/bin/ctx-init" >/dev/null 2>&1)
(cd "$HOME/wt-lkr/wb" && env -u Z_AGENT_CONTEXT "$LK/code/bin/ctx-init" >/dev/null 2>&1)

# SIGKILL during ctx-save in wa leaves locks that wb clears without sweeping wa
echo "wa edit" >> "$LK/data/workspaces/lkr/wa/TODO.md"
: >"$LK/kill.sigkill"
(cd "$HOME/wt-lkr/wa" && env -u Z_AGENT_CONTEXT \
  python3 -c 'import subprocess, sys; p = subprocess.Popen(sys.argv[1:], start_new_session=True); sys.exit(p.wait())' \
  "$LK/code/bin/ctx-save" "wa kill" >/dev/null 2>&1); krc=$?
pre_lock=0
[ $krc -ne 0 ] && [ ! -e "$LK/kill.sigkill" ] && [ -f "$LK/data/.git/index.lock" ] && pre_lock=1
echo "wb edit" >> "$LK/data/workspaces/lkr/wb/TODO.md"
out=$(cd "$HOME/wt-lkr/wb" && env -u Z_AGENT_CONTEXT "$LK/code/bin/ctx-save" "wb save" 2>&1); rc=$?
left_locks=$(find "$LK/data/.git" -maxdepth 1 -name '*.lock' ! -name 'ctx*.lock')
wb_files=$(git -C "$LK/data" show --name-only --format= HEAD)
wa_st=$(git -C "$LK/data" status --porcelain -- workspaces/lkr/wa)
if [ $pre_lock -eq 1 ] && [ $rc -eq 0 ] && [ -z "$left_locks" ] && [ ! -e "$LK/data/.git/ctx-git.in-progress" ] \
   && [ "$wb_files" = "workspaces/lkr/wb/TODO.md" ] && grep -q 'workspaces/lkr/wa/TODO.md' <<<"$wa_st"; then
  ok "SIGKILL in ctx-save leaves index.lock that a sibling session safely clears without sweeping wa"
else
  bad "sigkill ctx-save pre=$pre_lock krc=$krc rc=$rc locks=[$left_locks] wb=[$wb_files] wa=[$wa_st] out=[$out]"
fi
(cd "$HOME/wt-lkr/wa" && env -u Z_AGENT_CONTEXT "$LK/code/bin/ctx-save" "wa retry" >/dev/null 2>&1)

# Foreign index.lock without ctx-git.in-progress is left untouched
echo "wb edit 2" >> "$LK/data/workspaces/lkr/wb/TODO.md"
: >"$LK/data/.git/index.lock"
out=$(cd "$HOME/wt-lkr/wb" && env -u Z_AGENT_CONTEXT CTX_INDEX_LOCK_WAIT=0.2 "$LK/code/bin/ctx-save" "foreign lock" 2>&1); rc=$?
if [ $rc -ne 0 ] && [ -f "$LK/data/.git/index.lock" ] && grep -qF "rm -f $LK/data/.git/index.lock" <<<"$out"; then
  ok "foreign index.lock is preserved and ctx-save prints rm -f recovery guidance"
else
  bad "foreign lock rc=$rc exists=$([ -f "$LK/data/.git/index.lock" ] && echo yes || echo no) out=[$out]"
fi

# Transient foreign index.lock that clears during wait lets ctx-save succeed
(sleep 1.2 && rm -f "$LK/data/.git/index.lock") &
wait_pid=$!
out=$(cd "$HOME/wt-lkr/wb" && env -u Z_AGENT_CONTEXT CTX_INDEX_LOCK_WAIT=4 "$LK/code/bin/ctx-save" "wait clear" 2>&1); rc=$?
wait "$wait_pid"
if [ $rc -eq 0 ] && [ ! -e "$LK/data/.git/index.lock" ] \
   && [ -z "$(git -C "$LK/data" status --porcelain -- workspaces/lkr/wb)" ]; then
  ok "transient foreign index.lock that clears during wait lets ctx-save succeed"
else
  bad "transient lock rc=$rc out=[$out]"
fi

# Live git_pid recorded in ctx-git.in-progress prevents removing index.lock
echo "wb edit 3" >> "$LK/data/workspaces/lkr/wb/TODO.md"
sleep 30 &
live_pid=$!
printf 'parent=999999\ngit_pid=%d\n' "$live_pid" >"$LK/data/.git/ctx-git.in-progress"
: >"$LK/data/.git/index.lock"
out=$(cd "$HOME/wt-lkr/wb" && env -u Z_AGENT_CONTEXT CTX_INDEX_LOCK_WAIT=0.2 "$LK/code/bin/ctx-save" "live git" 2>&1); rc=$?
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true
if [ $rc -ne 0 ] && [ -f "$LK/data/.git/index.lock" ] && [ -f "$LK/data/.git/ctx-git.in-progress" ] \
   && grep -qF "git process $live_pid" <<<"$out"; then
  ok "ctx-git.in-progress with a still-alive git_pid never removes index.lock"
else
  bad "live pid rc=$rc lock=$([ -f "$LK/data/.git/index.lock" ] && echo yes || echo no) out=[$out]"
fi
rm -f "$LK/data/.git/index.lock" "$LK/data/.git/ctx-git.in-progress"

# Stale marker much older than index.lock does not remove the newer foreign lock
printf 'parent=999999\ngit_pid=999998\n' >"$LK/data/.git/ctx-git.in-progress"
touch -t 200001010000 "$LK/data/.git/ctx-git.in-progress"
: >"$LK/data/.git/index.lock"
out=$(cd "$HOME/wt-lkr/wb" && env -u Z_AGENT_CONTEXT CTX_INDEX_LOCK_WAIT=0.2 "$LK/code/bin/ctx-save" "newer foreign" 2>&1); rc=$?
if [ $rc -ne 0 ] && [ -f "$LK/data/.git/index.lock" ] && grep -qF "rm -f $LK/data/.git/index.lock" <<<"$out"; then
  ok "stale marker much older than index.lock does not delete the newer foreign lock"
else
  bad "newer foreign rc=$rc lock=$([ -f "$LK/data/.git/index.lock" ] && echo yes || echo no) out=[$out]"
fi
rm -f "$LK/data/.git/index.lock" "$LK/data/.git/ctx-git.in-progress"

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
