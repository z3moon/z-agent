#!/usr/bin/env bash
# Test ctx-init dir mode (--on, --off, topic creation/join, and guard checks).
#
# Usage  tests/test_dir_mode.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
export HOME=$S/home
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

W=$Z_AGENT_CONTEXT/workspaces
mkdir -p "$HOME"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
mkrepo() { git init -q -b "$2" "$1" && git -C "$1" commit -q --allow-empty -m init; }
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
data_head() { git -C "$Z_AGENT_CONTEXT" rev-parse HEAD; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
ws_json_is() {
  python3 -c 'import json, sys; sys.exit(json.load(open(sys.argv[1])) != {"path": sys.argv[2], "main_branch": sys.argv[3]})' "$@"
}
on()  { (cd "$1" && shift && "$BIN/ctx-init" --on "$@" 2>&1); }
off() { (cd "$1" && "$BIN/ctx-init" --off 2>&1); }

# Disabled non-git directory skips
N=$HOME/notes
mkdir -p "$N"
before=$(data_head)
out=$(cd "$N" && "$BIN/ctx-init" 2>&1); rc=$?
out2=$(cd "$N" && "$BIN/ctx-start" --session s1 2>&1); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && grep -q '^ctx-init: skip' <<<"$out" && grep -q '^ctx-start: skip' <<<"$out2" \
   && [ ! -e "$N/.agent-context" ] && [ ! -e "$W" ] && [ "$(data_head)" = "$before" ]; then
  ok "non-git directory skips before --on"; else bad "skip rc=$rc/$rc2 $out $out2"; fi

# Non-git directory
out=$(on "$N"); rc=$?
H=$W/notes/main/HANDOFF.md
if [ $rc -eq 0 ] && [ "$(readlink "$N/.agent-context")" = "$W/notes" ] && [ -f "$H" ] \
   && grep -qx 'topic: main' "$H" && grep -qx 'workspace: notes' "$H" \
   && ! grep -qE '^(branch|branch_dir|worktrees):' "$H" && ! grep -rqF '{{' "$W/notes" \
   && grep -qx '# TODO — main' "$W/notes/main/TODO.md" && grep -qx '# notes' "$W/notes/AGENTS.md" \
   && [ ! -e "$W/notes/TODO.md" ] \
   && ws_json_is "$W/notes/workspace.json" '~/notes' '' \
   && [ -z "$(data_status)" ] && [ "$(last_msg)" = "notes/main: bootstrap" ]; then
  ok "--on in non-git directory links workspace and creates topic main"; else bad "--on rc=$rc $out"; fi

cp "$H" "$S/h.main"
out=$(on "$N" --topic b); rc=$?
if [ $rc -eq 0 ] && grep -qx 'topic: b' "$W/notes/b/HANDOFF.md" && cmp -s "$H" "$S/h.main" \
   && [ "$(readlink "$N/.agent-context")" = "$W/notes" ] && [ "$(last_msg)" = "notes/b: bootstrap" ] \
   && [ -z "$(data_status)" ]; then
  ok "second topic shares workspace and keeps link unchanged"; else bad "second topic rc=$rc $out"; fi

echo wip >> "$W/notes/b/HANDOFF.md"
before=$(data_head)
out=$(on "$N" --topic b); rc=$?
if [ $rc -eq 0 ] && grep -q 'joined existing topic' <<<"$out" && [ "$(data_head)" = "$before" ] \
   && [ "$(data_status)" = " M workspaces/notes/b/HANDOFF.md" ]; then
  ok "existing topic joins without committing dirty edits"; else bad "join rc=$rc $out [$(data_status)]"; fi

echo "other session" >> "$W/notes/AGENTS.md"
out=$(on "$N" --topic c); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/c: bootstrap" ] && grep -q '^workspaces/notes/c/' <<<"$files" \
   && ! grep -qv '^workspaces/notes/c/' <<<"$files" \
   && [ "$(data_status)" = " M workspaces/notes/AGENTS.md"$'\n'" M workspaces/notes/b/HANDOFF.md" ]; then
  ok "new topic commit excludes sibling topic and workspace file edits"; else bad "topic isolation rc=$rc files=[$files] [$(data_status)]"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- workspaces/notes/b/HANDOFF.md workspaces/notes/AGENTS.md

# A rerun commits a topic whose bootstrap commit never landed, together with its new workspace files.
mkdir -p "$HOME/redo" && on "$HOME/redo" >/dev/null && git -C "$Z_AGENT_CONTEXT" reset -q HEAD~1
out=$(on "$HOME/redo"); rc=$?
if [ $rc -eq 0 ] && [ -z "$(data_status)" ] && [ "$(last_msg)" = "redo/main: bootstrap" ] \
   && git -C "$Z_AGENT_CONTEXT" cat-file -e HEAD:workspaces/redo/workspace.json; then
  ok "rerun commits an uncommitted topic with its workspace files"; else bad "uncommitted topic rc=$rc $out [$(data_status)]"; fi

mkdir -p "$N/sub"
before=$(data_head)
out=$(cd "$N/sub" && "$BIN/ctx-init" --on 2>"$S/err"); rc=$?
if [ $rc -eq 0 ] && [ "$(head -1 <<<"$out")" = "ctx-init: confirm nested workspace (notes-sub, ancestor dir-mode context exists)" ] \
   && grep -qF 'Current directory: ./sub (~/notes/sub)' <<<"$out" \
   && grep -qF '~/notes (current dir is ./sub):' <<<"$out" \
   && grep -qE '^    - main[[:space:]]+\(updated ' <<<"$out" \
   && grep -qE '^    - b[[:space:]]+\(updated ' <<<"$out" \
   && grep -qE '^    - c[[:space:]]+\(updated ' <<<"$out" \
   && grep -qE '^  1\. \(Recommended\) Create a new workspace and topic here \(~/notes/sub\): run .*/ctx-init --on --topic main --nested$' <<<"$out" \
   && grep -qE '^  2\. Use an ancestor directory'\''s workspace: .*restart.*~/notes' <<<"$out" \
   && grep -qE '^  3\. Cancel:' <<<"$out" \
   && [ ! -e "$N/sub/.agent-context" ] && [ ! -e "$W/notes-sub" ] \
   && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ]; then
  ok "non-git subdirectory under dir-mode ancestor prompts without writing"; else bad "subdir prompt rc=$rc $out [$(data_status)]"; fi

out=$(on "$N/sub" --nested); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$N/sub/.agent-context")" = "$W/notes-sub" ] && [ -f "$W/notes-sub/main/HANDOFF.md" ] \
   && [ ! -e "$W/notes/notes-sub" ] && [ -z "$(data_status)" ]; then
  ok "non-git subdirectory with --nested creates its own workspace"; else bad "subdir --nested rc=$rc $out"; fi

out=$(on "$N/sub" --topic t2); rc=$?
if [ $rc -eq 0 ] && grep -qx 'topic: t2' "$W/notes-sub/t2/HANDOFF.md" && ! grep -q 'confirm nested workspace' <<<"$out"; then
  ok "adding a topic in an already-enabled nested directory does not re-prompt"; else bad "nested second topic rc=$rc $out"; fi

# Multiple ancestors list every ancestor and one topic per line
mkdir -p "$N/sub/deep"
before=$(data_head)
out=$(cd "$N/sub/deep" && "$BIN/ctx-init" --on --topic deep-t 2>"$S/err"); rc=$?
ln_sub=$(grep -nF '  ~/notes/sub (current dir is ./deep):' <<<"$out" | cut -d: -f1)
ln_top=$(grep -nF '  ~/notes (current dir is ./sub/deep):' <<<"$out" | cut -d: -f1)
if [ $rc -eq 0 ] && [ "$(head -1 <<<"$out")" = "ctx-init: confirm nested workspace (notes-sub-deep, ancestor dir-mode context exists)" ] \
   && grep -qF 'Current directory: ./deep (~/notes/sub/deep)' <<<"$out" \
   && [ -n "$ln_sub" ] && [ -n "$ln_top" ] && [ "$ln_sub" -lt "$ln_top" ] \
   && grep -qE '^    - t2[[:space:]]+\(updated ' <<<"$out" \
   && grep -qE '^    - c[[:space:]]+\(updated ' <<<"$out" \
   && grep -qF -- '--on --topic deep-t --nested' <<<"$out" \
   && grep -qF '~/notes/sub' <<<"$out" && grep -qF '~/notes' <<<"$out" \
   && [ ! -e "$N/sub/deep/.agent-context" ] && [ ! -e "$W/notes-sub-deep" ] \
   && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ]; then
  ok "multiple dir-mode ancestors are all listed with one topic per line"; else bad "multi ancestor rc=$rc $out"; fi

# Ancestor with no active topics shows (no active topics)
mkdir -p "$HOME/emptyanc/child"
on "$HOME/emptyanc" >/dev/null
mv "$W/emptyanc/main" "$W/emptyanc/_archive/main"
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m archive-emptyanc
before=$(data_head)
out=$(on "$HOME/emptyanc/child"); rc=$?
if [ $rc -eq 0 ] && grep -qF '  ~/emptyanc (current dir is ./child):' <<<"$out" \
   && grep -qxF '    - (no active topics)' <<<"$out" \
   && [ ! -e "$HOME/emptyanc/child/.agent-context" ] && [ "$(data_head)" = "$before" ]; then
  ok "ancestor with no active topics shows (no active topics)"; else bad "empty ancestor rc=$rc $out"; fi

# Repo-tool style sub-git-repo (.git symlink to .repo/projects/...) under dir-mode ancestor
AOSP=$HOME/aosp
mkdir -p "$AOSP/.repo/projects/pkgs" "$AOSP/pkgs/core"
on "$AOSP" --topic wsi >/dev/null
mkrepo "$AOSP/pkgs/core" main
mv "$AOSP/pkgs/core/.git" "$AOSP/.repo/projects/pkgs/core.git"
ln -s ../../.repo/projects/pkgs/core.git "$AOSP/pkgs/core/.git"
before=$(data_head)
out=$(on "$AOSP/pkgs/core"); rc=$?
if [ $rc -eq 0 ] && grep -q '^ctx-init: confirm nested workspace (' <<<"$out" \
   && grep -qF 'Current directory: ./pkgs/core (~/aosp/pkgs/core)' <<<"$out" \
   && grep -qF '  ~/aosp (current dir is ./pkgs/core):' <<<"$out" \
   && grep -qE '^    - wsi[[:space:]]+\(updated ' <<<"$out" \
   && [ ! -e "$AOSP/pkgs/core/.agent-context" ] && [ "$(data_head)" = "$before" ]; then
  ok "sub-git-repo with symlinked .git under dir-mode ancestor prompts without writing"; else bad "aosp prompt rc=$rc $out"; fi
out=$(on "$AOSP/pkgs/core" --nested); rc=$?
if [ $rc -eq 0 ] && [ -L "$AOSP/pkgs/core/.agent-context" ] && [ -z "$(git -C "$AOSP/pkgs/core" status --porcelain)" ] \
   && [ -z "$(data_status)" ]; then
  ok "sub-git-repo with symlinked .git creates independent workspace with --nested"; else bad "aosp --nested rc=$rc $out"; fi

# Undetectable main branch under dir-mode ancestor prompts nested first and keeps --nested in --main-branch hint
mkrepo "$AOSP/pkgs/trunkrepo" trunk
before=$(data_head)
out=$(on "$AOSP/pkgs/trunkrepo"); rc=$?
if [ $rc -eq 0 ] && grep -q '^ctx-init: confirm nested workspace (' <<<"$out" \
   && [ ! -e "$AOSP/pkgs/trunkrepo/.agent-context" ] && [ "$(data_head)" = "$before" ]; then
  ok "undetectable main branch under ancestor still prompts nested workspace first"; else bad "trunk nested prompt rc=$rc $out"; fi
out=$(on "$AOSP/pkgs/trunkrepo" --nested); rc=$?
if [ $rc -ne 0 ] && grep -q -- '--on --topic main --nested --main-branch' <<<"$out" \
   && [ ! -e "$AOSP/pkgs/trunkrepo/.agent-context" ]; then
  ok "--nested preserves --nested in undetectable main-branch rerun hint"; else bad "trunk --nested hint rc=$rc $out"; fi
out=$(on "$AOSP/pkgs/trunkrepo" --nested --main-branch trunk); rc=$?
if [ $rc -eq 0 ] && [ -L "$AOSP/pkgs/trunkrepo/.agent-context" ] && ws_json_is "$W/aosp-pkgs-trunkrepo/workspace.json" '~/aosp/pkgs/trunkrepo' trunk; then
  ok "--on --nested --main-branch succeeds"; else bad "trunk --nested --main-branch rc=$rc $out"; fi

mkdir -p "$HOME/empty"
out=$(on "$HOME/empty" --topic t1); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$HOME/empty/.agent-context")" = "$W/empty" ] && grep -qx 'topic: t1' "$W/empty/t1/HANDOFF.md"; then
  ok "empty directory"; else bad "empty dir rc=$rc $out"; fi

# Git checkout
P=$HOME/dev/proj
mkrepo "$P" main
mkdir -p "$P/src"
out=$(on "$P/src"); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$P/.agent-context")" = "$W/dev-proj" ] && [ ! -e "$P/src/.agent-context" ] \
   && [ ! -e "$P/src/.git" ] && grep -qx '.agent-context' "$P/.git/info/exclude" \
   && [ -z "$(git -C "$P" status --porcelain)" ] && ws_json_is "$W/dev-proj/workspace.json" '~/dev/proj' main; then
  ok "--on in git subdirectory links repo root and updates info/exclude"; else bad "git checkout rc=$rc $out"; fi

git -C "$P" worktree add -q -b wt-x "$S/wt/wt-x" main
(cd "$S/wt/wt-x" && "$BIN/ctx-init" >/dev/null 2>&1)
before=$(data_head)
out=$(on "$P" --topic wt-x); rc=$?
if [ $rc -ne 0 ] && grep -q 'worktree context name' <<<"$out" && [ "$(readlink "$S/wt/wt-x/.agent-context")" = "$W/dev-proj/wt-x" ] \
   && ! grep -q '^topic:' "$W/dev-proj/wt-x/HANDOFF.md" && [ "$(data_head)" = "$before" ] && [ -z "$(data_status)" ]; then
  ok "rejects topic name colliding with worktree context"; else bad "worktree collision rc=$rc $out"; fi

for m in --on --off; do
  out=$(cd "$S/wt/wt-x" && "$BIN/ctx-init" $m 2>&1); rc=$?
  if [ $rc -ne 0 ] && [ "$(readlink "$S/wt/wt-x/.agent-context")" = "$W/dev-proj/wt-x" ]; then
    ok "rejects $m inside worktree"; else bad "worktree $m rc=$rc $out"; fi
done

mkrepo "$HOME/up" trunk
git clone -q "$HOME/up" "$HOME/dev/cl"
out=$(on "$HOME/dev/cl"); rc=$?
if [ $rc -eq 0 ] && [ -L "$HOME/dev/cl/.agent-context" ] && ws_json_is "$W/dev-cl/workspace.json" '~/dev/cl' trunk; then
  ok "clone detects main branch from origin/HEAD"; else bad "clone rc=$rc $out"; fi

mkrepo "$HOME/dev/tr" trunk
out=$(on "$HOME/dev/tr"); rc=$?
if [ $rc -ne 0 ] && grep -q -- '--on --topic main --main-branch' <<<"$out" && [ ! -e "$W/dev-tr" ] && [ ! -e "$HOME/dev/tr/.agent-context" ]; then
  ok "undetectable main branch stops without writing and hints --main-branch"; else bad "main branch hint rc=$rc $out"; fi
out=$(on "$HOME/dev/tr" --main-branch trunk); rc=$?
if [ $rc -eq 0 ] && ws_json_is "$W/dev-tr/workspace.json" '~/dev/tr' trunk; then
  ok "--on --main-branch"; else bad "--on --main-branch rc=$rc $out"; fi

before=$(data_head)
out=$(cd "$P/.git" && "$BIN/ctx-init" --on 2>&1); rc=$?
if [ $rc -ne 0 ] && [ ! -e "$P/.git/.agent-context" ] && [ "$(data_head)" = "$before" ]; then
  ok "rejects --on inside .git"; else bad "inside .git rc=$rc $out"; fi

# Rejections
before=$(data_head); ls_before=$(ls -A "$W" "$W/notes")
for t in '../x' 'a/b' '.hidden' '-x' '_archive' '_lessons' 'café' 'a b' ''; do
  out=$(on "$N" --topic "$t"); rc=$?
  if [ $rc -ne 0 ]; then ok "rejects topic name '$t'"; else bad "accepted topic name '$t' $out"; fi
done
for args in "--topic x" "--off --topic x" "--on --off" "--off --main-branch main" "--nested" "--off --nested"; do
  out=$(cd "$N" && "$BIN/ctx-init" $args 2>&1); rc=$?
  if [ $rc -ne 0 ]; then ok "rejects flag combination '$args'"; else bad "accepted flags '$args' $out"; fi
done
out=$(on "$HOME"); rc=$?
if [ $rc -ne 0 ] && grep -q 'cannot derive workspace name' <<<"$out" && [ ! -e "$HOME/.agent-context" ]; then
  ok "rejects enabling ~"; else bad "~ rc=$rc $out"; fi
if [ "$(data_head)" = "$before" ] && [ "$(ls -A "$W" "$W/notes")" = "$ls_before" ] && [ -z "$(data_status)" ]; then
  ok "rejected calls leave no changes behind"; else bad "dirty after rejections [$(data_status)]"; fi

# Existing .agent-context
mkdir -p "$HOME/d1/.agent-context" "$HOME/d1/sub"
out=$(on "$HOME/d1"); rc=$?
if [ $rc -ne 0 ] && [ -d "$HOME/d1/.agent-context" ] && [ ! -L "$HOME/d1/.agent-context" ] && [ ! -e "$W/d1" ]; then
  ok "stops when .agent-context is not a symlink"; else bad "non-symlink rc=$rc $out"; fi
out=$(on "$HOME/d1/sub"); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$HOME/d1/sub/.agent-context")" = "$W/d1-sub" ] && ! grep -q 'confirm nested workspace' <<<"$out"; then
  ok "non-symlink .agent-context in ancestor does not trigger nested prompt"; else bad "non-symlink anc rc=$rc $out"; fi
mkdir -p "$HOME/d2" "$S/elsewhere"; ln -s "$S/elsewhere" "$HOME/d2/.agent-context"
out=$(on "$HOME/d2"); rc=$?
if [ $rc -ne 0 ] && [ "$(readlink "$HOME/d2/.agent-context")" = "$S/elsewhere" ] && [ ! -e "$W/d2" ]; then
  ok "stops when .agent-context points elsewhere"; else bad "other symlink rc=$rc $out"; fi
mkdir -p "$HOME/d3"; ln -s "$S/gone" "$HOME/d3/.agent-context"
out=$(on "$HOME/d3"); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$HOME/d3/.agent-context")" = "$W/d3" ]; then
  ok "replaces broken .agent-context symlink"; else bad "broken symlink rc=$rc $out"; fi

# Disable with --off
before=$(data_head)
out=$(off "$N"); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$N/.agent-context" ] && [ ! -L "$N/.agent-context" ] \
   && [ -f "$W/notes/main/HANDOFF.md" ] && [ -f "$W/notes/b/HANDOFF.md" ] && [ "$(data_head)" = "$before" ] \
   && grep -qxF 'Status line: z-agent: off (supersedes any earlier [z-agent turn] line for this turn)' <<<"$out" \
   && [ -z "$(data_status)" ]; then
  ok "--off removes only symlink and keeps topics"; else bad "--off rc=$rc $out"; fi
out=$(off "$N"); rc=$?
if [ $rc -eq 0 ] && grep -q 'already disabled' <<<"$out" && ! grep -q '^Status line: ' <<<"$out"; then
  ok "--off on already disabled directory"; else bad "second --off rc=$rc $out"; fi
out=$(off "$P/src"); rc=$?
if [ $rc -eq 0 ] && [ ! -L "$P/.agent-context" ]; then
  ok "--off inside git subdir removes repo root symlink"; else bad "git --off rc=$rc $out"; fi
out=$(off "$HOME/d1"); rc=$?
if [ $rc -ne 0 ] && [ -d "$HOME/d1/.agent-context" ]; then
  ok "--off refuses to delete non-symlink .agent-context"; else bad "non-symlink --off rc=$rc $out"; fi

before=$(data_head)
out=$(on "$N" --topic b); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$N/.agent-context")" = "$W/notes" ] && grep -q 'joined existing topic' <<<"$out" \
   && [ "$(data_head)" = "$before" ]; then
  ok "re-enabling joins existing topic"; else bad "re-enable rc=$rc $out"; fi

out=$(on "$N" --topic lessons); rc=$?
if [ $rc -eq 0 ] && [ -d "$W/notes/lessons/workfiles" ] && grep -qx 'topic: lessons' "$W/notes/lessons/HANDOFF.md"; then
  ok "lessons is allowed as a topic name now that workspace lessons live in _lessons"; else bad "topic lessons rc=$rc $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
