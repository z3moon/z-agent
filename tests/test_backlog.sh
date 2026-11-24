#!/usr/bin/env bash
# Test ctx-save --backlog in a linked worktree and in dir mode.
#
# Usage  tests/test_backlog.sh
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
data_head() { git -C "$Z_AGENT_CONTEXT" rev-parse HEAD; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
last_files() { git -C "$Z_AGENT_CONTEXT" log -1 --name-status --format=; }
item() { printf -- '---\nid: %s\nstatus: open\npriority: P1\ngoal: hygiene\nchecked: 2026-01-01\n---\n# %s\n' "$1" "$2"; }

mkdir -p "$HOME" "$Z_AGENT_CONTEXT/workspaces/repo"
printf '# demo\n' > "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md"
printf '{"path": "~/repo", "main_branch": "main"}\n' > "$Z_AGENT_CONTEXT/workspaces/repo/workspace.json"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m seed

git init -q -b main "$HOME/repo" && git -C "$HOME/repo" commit -q --allow-empty -m init
WT="$S/wt/wt-a"
git -C "$HOME/repo" worktree add -q -b wt-a "$WT" main
(cd "$WT" && "$BIN/ctx-init" >/dev/null 2>&1)
R=$Z_AGENT_CONTEXT/workspaces/repo
BL=$R/_backlog
save() { (cd "$WT" && "$BIN/ctx-save" "$@" 2>&1); }

# Add commits only the named item, leaving branch WIP, AGENTS.md, and other items alone.
mkdir -p "$BL"
item B1 one > "$BL/B1-one.md"
item B2 two > "$BL/B2-two.md"
echo wip >> "$R/wt-a/TODO.md"
echo draft >> "$R/AGENTS.md"
out=$(save --backlog B1-one.md "add B1"); rc=$?
st=$(git -C "$Z_AGENT_CONTEXT" status --porcelain)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "repo/backlog: add B1" ] \
   && [ "$(last_files)" = "A	workspaces/repo/_backlog/B1-one.md" ] \
   && grep -qx ' M workspaces/repo/AGENTS.md' <<<"$st" && grep -qx ' M workspaces/repo/wt-a/TODO.md' <<<"$st" \
   && grep -qx '?? workspaces/repo/_backlog/B2-two.md' <<<"$st"; then
  ok "--backlog adds one item without sweeping in branch WIP or AGENTS.md"; else bad "add rc=$rc st=[$st] $out"; fi

# Edit
echo "more" >> "$BL/B1-one.md"
out=$(save --backlog B1-one.md "edit B1"); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "repo/backlog: edit B1" ] \
   && [ "$(last_files)" = "M	workspaces/repo/_backlog/B1-one.md" ]; then
  ok "--backlog commits an edit"; else bad "edit rc=$rc files=[$(last_files)] $out"; fi

# Delete of a tracked item is committed even though the file is gone.
rm "$BL/B1-one.md"
out=$(save --backlog B1-one.md "remove B1"); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "repo/backlog: remove B1" ] \
   && [ "$(last_files)" = "D	workspaces/repo/_backlog/B1-one.md" ] \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" ls-files -- workspaces/repo/_backlog/B1-one.md)" ]; then
  ok "--backlog commits a deletion"; else bad "delete rc=$rc files=[$(last_files)] $out"; fi

# Missing and never-tracked file
head=$(data_head)
out=$(save --backlog B9-none.md "x"); rc=$?
if [ $rc -ne 0 ] && grep -q 'backlog file not found' <<<"$out" && [ "$(data_head)" = "$head" ]; then
  ok "--backlog rejects a missing file"; else bad "missing rc=$rc $out"; fi

# Bad names commit nothing.
good=1
for n in "" ".B2-two.md" "../AGENTS.md" "_backlog/B2-two.md" ".." "B*" "B?-two.md" "B[2]-two.md"; do
  o=$(save --backlog "$n" "x") && { good=0; echo "  accepted [$n]: $o"; }
done
if [ $good -eq 1 ] && [ "$(data_head)" = "$head" ]; then
  ok "--backlog rejects paths, dot names, and glob characters"; else bad "bad names"; fi

# Option conflicts
o1=$(save --backlog B2-two.md --lesson L1.md); r1=$?
o2=$(save --backlog B2-two.md --backlog B2-two.md); r2=$?
o3=$(save --workspace --backlog B2-two.md); r3=$?
if [ $r1 -ne 0 ] && grep -q 'cannot combine --lesson with --backlog' <<<"$o1" \
   && [ $r2 -ne 0 ] && grep -q 'duplicate option: --backlog' <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'cannot combine --backlog with --workspace' <<<"$o3" && [ "$(data_head)" = "$head" ]; then
  ok "--backlog conflicts with other modes"; else bad "conflicts $o1 | $o2 | $o3"; fi

# Dir mode resolves the workspace without a topic and keeps topic WIP out.
N=$HOME/notes
mkdir -p "$N"
(cd "$N" && "$BIN/ctx-init" --on >/dev/null 2>&1)
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m bootstrap
NB=$Z_AGENT_CONTEXT/workspaces/notes/_backlog
mkdir -p "$NB"
item B1 note > "$NB/B1-note.md"
echo wip >> "$Z_AGENT_CONTEXT/workspaces/notes/main/TODO.md"
out=$(cd "$N" && "$BIN/ctx-save" --backlog B1-note.md "add B1" 2>&1); rc=$?
st=$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/notes)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/backlog: add B1" ] \
   && [ "$(last_files)" = "A	workspaces/notes/_backlog/B1-note.md" ] \
   && [ "$st" = " M workspaces/notes/main/TODO.md" ]; then
  ok "--backlog works in dir mode"; else bad "dir mode rc=$rc st=[$st] $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
