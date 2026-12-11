#!/usr/bin/env bash
# Test archiving dir-mode topics (moves directory only, handles -2 collisions, checks session binding).
#
# Usage  tests/test_dir_archive.sh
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

W=$Z_AGENT_CONTEXT/workspaces
mkdir -p "$HOME"
git init -q -b main "$Z_AGENT_CONTEXT" && git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
data_head() { git -C "$Z_AGENT_CONTEXT" rev-parse HEAD; }
data_commit() { git -C "$Z_AGENT_CONTEXT" add -A && { git -C "$Z_AGENT_CONTEXT" diff --cached --quiet || git -C "$Z_AGENT_CONTEXT" commit -q -m "$1"; }; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
fm() { sed -n "s/^$2: //p" "$1" | head -1; }
on() { (cd "$1" && shift && "$BIN/ctx-init" --on "$@" >/dev/null 2>&1); }
bind() {
  python3 - "$@" <<'PY'
import re, sys
path, ids = sys.argv[1], sys.argv[2:]
s = open(path).read()
block = "sessions:" + "".join("\n  - " + i for i in ids) if ids else "sessions: []"
s = re.sub(r"^sessions:.*\n( *- .*\n)*", block + "\n", s, count=1, flags=re.M)
open(path, "w").write(s)
PY
}
ar() {
  local i=$1 d=$2
  shift 2
  if [ "$i" = - ]; then
    (cd "$d" && "$BIN/ctx-archive" "$@" 2>&1)
  else
    (cd "$d" && ANTIGRAVITY_CONVERSATION_ID=$i "$BIN/ctx-archive" "$@" 2>&1)
  fi
}

N=$HOME/notes
mkdir -p "$N"
for t in main b c d e; do on "$N" --topic "$t"; done
bind "$W/notes/main/HANDOFF.md" sid-m
bind "$W/notes/b/HANDOFF.md" sid-b
bind "$W/notes/c/HANDOFF.md" sid-c
data_commit binds

# Archive via --topic inside enabled directory
echo wip >> "$W/notes/c/TODO.md"
out=$(ar sid-b "$N" --topic b --abandoned); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
AB=$W/notes/_archive/b/HANDOFF.md
if [ $rc -eq 0 ] && [ ! -e "$W/notes/b" ] && grep -qxF 'ctx-archive: b -> _archive/b (abandoned)' <<<"$out" \
   && [ "$(last_msg)" = "notes/b: archive (abandoned)" ] && ! grep -q 'notes/c/' <<<"$files" \
   && [ "$(fm "$AB" status)" = abandoned ] && [ "$(fm "$AB" topic)" = b ] && [ "$(python3 "$BIN/_ctx_links.py" get "$N" dir)" = "$W/notes" ] \
   && ! grep -qE 'checkout|worktree|branch' <<<"$out" && [ "$(data_status)" = " M workspaces/notes/c/TODO.md" ]; then
  ok "topic archive moves only directory and preserves link and sibling dirty files"; else bad "--topic archive rc=$rc $out [$(data_status)]"; fi

out=$(ar sid-m "$N" --topic c --abandoned); rc=$?
if [ $rc -ne 0 ] && grep -q 'is bound to topic' <<<"$out" && [ -d "$W/notes/c" ] && [ "$(fm "$W/notes/c/HANDOFF.md" status)" = active ]; then
  ok "stops when session is bound to a different topic"; else bad "different topic rc=$rc $out"; fi
out=$(ar sid-c "$N" --abandoned); rc=$?
if [ $rc -eq 0 ] && grep -qxF 'ctx-archive: c -> _archive/c (abandoned)' <<<"$out" && [ -z "$(data_status)" ]; then
  ok "without --topic archives the session's bound topic"; else bad "session topic rc=$rc $out [$(data_status)]"; fi
before=$(data_head)
out=$(ar - "$N" --abandoned); rc=$?
out2=$(ar - "$N" --topic nope --abandoned); rc2=$?
if [ $rc -ne 0 ] && grep -q 'cannot determine topic' <<<"$out" && [ $rc2 -ne 0 ] && grep -q 'topic nope does not exist' <<<"$out2" \
   && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ]; then
  ok "stops when topic is ambiguous or missing"; else bad "ambiguous/missing rc=$rc/$rc2 $out $out2"; fi

# Guards
out=$(ar - "$N" --topic d --merged); rc=$?
if [ $rc -ne 0 ] && grep -q '★ Impact' <<<"$out" && [ "$(fm "$W/notes/d/HANDOFF.md" status)" = active ] && [ -z "$(data_status)" ]; then
  ok "merged topic also checks for ★ Impact"; else bad "missing impact rc=$rc $out"; fi
printf '# d\n\n## ★ Impact: d\n\n- KR: hygiene\n- Change: Measured — done\n- Evidence: PR #1\n' > "$W/notes/d/history/2026-01-01-d.md"
out=$(ar - "$N" --topic d --merged); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/d: archive (merged)" ] && [ "$(fm "$W/notes/_archive/d/HANDOFF.md" status)" = merged ]; then
  ok "archives merged topic when ★ Impact exists"; else bad "with impact rc=$rc $out"; fi
out=$(ar - "$N" --topic e --merged --no-impact); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/e: archive (merged, no-impact)" ] && grep -q 'no-impact' <<<"$out"; then
  ok "topic --no-impact"; else bad "--no-impact rc=$rc $out"; fi
out=$(ar - "$N" --topic main --abandoned --keep-worktree); rc=$?
if [ $rc -ne 0 ] && grep -q -- '--keep-worktree is only for worktree contexts' <<<"$out" && [ -d "$W/notes/main" ]; then
  ok "rejects --keep-worktree for topics"; else bad "--keep-worktree rc=$rc $out"; fi

# Archive from outside via -w
on "$N" --topic b
out=$(ar sid-m /tmp -w notes b --abandoned); rc=$?
if [ $rc -eq 0 ] && grep -qxF 'ctx-archive: b -> _archive/b-2 (abandoned)' <<<"$out" && [ "$(fm "$W/notes/_archive/b-2/HANDOFF.md" topic)" = b ] \
   && [ "$(fm "$AB" status)" = abandoned ] && [ "$(last_msg)" = "notes/b: archive (abandoned)" ] && [ -z "$(data_status)" ]; then
  ok "-w archives topic with -2 collision suffix without checking session ID"; else bad "-w topic rc=$rc $out"; fi

mkdir -p "$W/notes/_lessons"
for a in "-w notes _lessons" "-w notes _archive" "-w notes ../notes" "--topic main -w notes" "--topic main main"; do
  out=$(ar - /tmp $a --abandoned); rc=$?
  if [ $rc -ne 0 ] && [ -d "$W/notes/main" ] && [ -z "$(data_status)" ]; then ok "rejects: $a"; else bad "accepted: $a rc=$rc $out"; fi
done
out=$(ar - /tmp --abandoned); rc=$?
if [ $rc -ne 0 ] && grep -q 'branch_dir is required' <<<"$out"; then
  ok "outside enabled dir requires branch_dir"; else bad "missing name rc=$rc $out"; fi

# Git checkout dir mode and sibling worktree
P=$HOME/dev/proj
has_branch() { git -C "$P" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
git init -q -b main "$P" && git -C "$P" commit -q --allow-empty -m init
git -C "$P" branch keep-me
on "$P" --topic t1
on "$P" --topic t2
git -C "$P" worktree add -q -b wt-x "$S/wt/wt-x" main
(cd "$S/wt/wt-x" && "$BIN/ctx-init" >/dev/null 2>&1)
data_commit proj
out=$(ar - "$P" t1 --abandoned); rc=$?
if [ $rc -ne 0 ] && grep -qF -- '--topic t1' <<<"$out" && [ -d "$W/dev-proj/t1" ]; then
  ok "passing topic by positional name inside enabled dir hints --topic"; else bad "positional topic rc=$rc $out"; fi
out=$(ar - "$P" --topic t1 --abandoned); rc=$?
if [ $rc -eq 0 ] && [ -d "$W/dev-proj/_archive/t1" ] && [ -d "$P/.git" ] && has_branch keep-me && has_branch wt-x \
   && [ -f "$S/wt/wt-x/.git" ] && [ "$(python3 "$BIN/_ctx_links.py" get "$S/wt/wt-x" worktree)" = "$W/dev-proj/wt-x" ] \
   && [ "$(python3 "$BIN/_ctx_links.py" get "$P" dir)" = "$W/dev-proj" ] && [ -z "$(git -C "$P" status --porcelain)" ]; then
  ok "git checkout dir-mode topic archive leaves repo, branches, and worktrees untouched"; else bad "git dir topic rc=$rc $out"; fi
out=$(ar - "$S/wt/wt-x" --topic t2 --abandoned); rc=$?
if [ $rc -ne 0 ] && grep -q 'worktrees do not use topics' <<<"$out" && [ -d "$W/dev-proj/t2" ]; then
  ok "rejects --topic inside worktree"; else bad "worktree --topic rc=$rc $out"; fi

# Archive normalized topic via raw --topic name
on "$N" --topic 't/nodelete'
data_commit norm-topic
out=$(ar - "$N" --topic 't / nodelete' --abandoned); rc=$?
if [ $rc -eq 0 ] && grep -qxF 'ctx-archive: t-nodelete -> _archive/t-nodelete (abandoned)' <<<"$out" \
   && [ -d "$W/notes/_archive/t-nodelete" ] && [ ! -e "$W/notes/t-nodelete" ] && [ -z "$(data_status)" ]; then
  ok "ctx-archive normalizes --topic"; else bad "norm archive rc=$rc $out [$(data_status)]"; fi

# Last topic archived leaves link intact and prompts to pick/create topic
out=$(ar sid-m "$N" --topic main --abandoned); rc=$?
s=$(cd "$N" && ANTIGRAVITY_CONVERSATION_ID=sid-m "$BIN/ctx-start" --session sid-m 2>/dev/null)
if [ $rc -eq 0 ] && [ "$(head -1 <<<"$s")" = "ctx-start: choose a topic (notes, no topics exist)" ] \
   && [ "$(python3 "$BIN/_ctx_links.py" get "$N" dir)" = "$W/notes" ]; then
  ok "archiving last topic keeps link and ctx-start reports no topics"; else bad "last topic rc=$rc $out $s"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
