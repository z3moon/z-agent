#!/usr/bin/env bash
# Test ctx-init, ctx-status, and ctx-archive across worktree locations and repository types.
#
# Usage  tests/test_init_resolve.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
export HOME=$S
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

mkdir -p "$Z_AGENT_CONTEXT"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed

git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init

# Main checkout is skipped by ctx-init and rejected by ctx-status/ctx-save.
out=$(cd "$S/repo" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'skip' <<<"$out" && [ ! -e "$S/repo/.agent-context" ]; then
  ok "main checkout ctx-init skips"; else bad "main checkout ctx-init rc=$rc $out"; fi
out=$(cd "$S/repo" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'not a linked worktree' <<<"$out"; then
  ok "main checkout ctx-status rejected"; else bad "main checkout ctx-status rc=$rc $out"; fi
out=$(cd "$S/repo" && "$BIN/ctx-save" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'not a linked worktree' <<<"$out"; then
  ok "main checkout ctx-save rejected"; else bad "main checkout ctx-save rc=$rc $out"; fi

# Different worktree layouts all resolve to the same main repo workspace.
for wt in "$S/wt/wt-a" "$S/repo/.claude/worktrees/wt-b" "$S/codex/worktrees/1234/wt-c"; do
  name=$(basename "$wt")
  git -C "$S/repo" worktree add -q -b "$name" "$wt" main
  out=$(cd "$wt" && "$BIN/ctx-init" 2>&1); rc=$?
  if [ $rc -eq 0 ] && [ -f "$Z_AGENT_CONTEXT/workspaces/repo/$name/HANDOFF.md" ] \
     && [ "$(python3 "$BIN/_ctx_links.py" get "$wt" worktree)" = "$Z_AGENT_CONTEXT/workspaces/repo/$name" ] \
     && [ ! -e "$wt/.agent-context" ] && [ ! -L "$wt/.agent-context" ]; then
    ok "ctx-init $wt"; else bad "ctx-init $wt rc=$rc $out"; fi
done

# Placeholder substitution touches only the newly created context directory.
OLD="$Z_AGENT_CONTEXT/workspaces/repo/wt-a/history/2026-01-01-ph.md"
printf 'branch: {{BRANCH}}\n' > "$OLD"
git -C "$S/repo" worktree add -q -b wt-d "$S/wt/wt-d" main
out=$(cd "$S/wt/wt-d" && "$BIN/ctx-init" 2>&1); rc=$?
NEW="$Z_AGENT_CONTEXT/workspaces/repo/wt-d"
if [ $rc -eq 0 ] && grep -qxF 'branch: {{BRANCH}}' "$OLD" && grep -qx 'branch: wt-d' "$NEW/HANDOFF.md" \
   && ! grep -rqF '{{' "$NEW" && grep -qx '# repo' "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md"; then
  ok "placeholders substituted only in newly created files"; else bad "placeholder scope rc=$rc $out $(cat "$OLD")"; fi

if grep -qF '~/.config/z-agent/.code/AGENTS.md' "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md" \
   && ! grep -qF '../../AGENTS.md' "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md" \
   && grep -qF '~/.config/z-agent/.code/AGENTS.md' "$NEW/HANDOFF.md" \
   && ! grep -qF '../../AGENTS.md' "$NEW/HANDOFF.md"; then
  ok "bootstrapped AGENTS.md and HANDOFF.md point to installed shared AGENTS.md"
else
  bad "shared AGENTS.md link ws=$(grep -n AGENTS.md "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md") handoff=$(grep -n AGENTS.md "$NEW/HANDOFF.md")"
fi

out=$(cd "$S/wt/wt-a" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '(none)' <<<"$out"; then
  ok "ctx-status works without strategy layer"; else bad "no strategy rc=$rc $out"; fi

mkdir -p "$S/strategy/okr"
printf -- '---\nas_of: 2026-01-01\nreview_by: 9999-12-31\n---\n\n## Focus This Quarter\n\n- KR1 test\n' > "$S/strategy/STRATEGY.md"
printf 'KR1\n' > "$S/strategy/okr/2026-q1.md"
out=$(cd "$S/wt/wt-a" && Z_AGENT_STRATEGY=$S/strategy "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'KR1 test' <<<"$out" && grep -q 'metrics is empty' <<<"$out"; then
  ok "ctx-status reads strategy layer and flags empty metrics"; else bad "with strategy rc=$rc $out"; fi

printf '\n## ★ Impact: x\n\n- KR: hygiene\n- Change: Measured — done\n- Evidence: PR #1\n' >> "$Z_AGENT_CONTEXT/workspaces/repo/wt-b/history/2026-01-01-x.md"
out=$(cd /tmp && "$BIN/ctx-archive" -w repo wt-b --merged 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -d "$Z_AGENT_CONTEXT/workspaces/repo/_archive/wt-b" ] \
   && [ ! -e "$S/repo/.claude/worktrees/wt-b/.git" ] && [ -z "$(python3 "$BIN/_ctx_links.py" get "$S/repo/.claude/worktrees/wt-b" worktree)" ]; then
  ok "ctx-archive detaches nested worktree"; else bad "ctx-archive rc=$rc $out"; fi

# Unrecognized main branch stops and asks for --main-branch.
git init -q -b trunk "$S/other" && git -C "$S/other" commit -q --allow-empty -m init
git -C "$S/other" worktree add -q -b feat "$S/elsewhere/feat" trunk
out=$(cd "$S/elsewhere/feat" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q -- '--main-branch' <<<"$out" \
   && [ ! -e "$Z_AGENT_CONTEXT/workspaces/other" ] && [ -z "$(python3 "$BIN/_ctx_links.py" get "$S/elsewhere/feat" worktree)" ]; then
  ok "prompts for --main-branch when undetectable"; else bad "main branch prompt rc=$rc $out"; fi
out=$(cd "$S/elsewhere/feat" && "$BIN/ctx-init" --main-branch trunk 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -f "$Z_AGENT_CONTEXT/workspaces/other/feat/HANDOFF.md" ] \
   && [ "$(python3 "$BIN/_ctx_links.py" get "$S/elsewhere/feat" worktree)" = "$Z_AGENT_CONTEXT/workspaces/other/feat" ] \
   && python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])) != {"path": "~/other", "main_branch": "trunk"})' \
        "$Z_AGENT_CONTEXT/workspaces/other/workspace.json" \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/other)" ]; then
  ok "ctx-init --main-branch"; else bad "ctx-init --main-branch rc=$rc $out"; fi

git clone -q "$S/other" "$S/cl"
git -C "$S/cl" worktree add -q -b cl-wt "$S/elsewhere/cl-wt" trunk
out=$(cd "$S/elsewhere/cl-wt" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qF '"main_branch": "trunk"' "$Z_AGENT_CONTEXT/workspaces/cl/workspace.json"; then
  ok "detects main branch from origin/HEAD"; else bad "origin/HEAD rc=$rc $out"; fi

git clone -q --bare "$S/repo" "$S/bare.git"
git --git-dir="$S/bare.git" worktree add -q -b bare-wt "$S/bare-wts/bare-wt" main
out=$(cd "$S/bare-wts/bare-wt" && "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(python3 "$BIN/_ctx_links.py" get "$S/bare-wts/bare-wt" worktree)" = "$Z_AGENT_CONTEXT/workspaces/bare.git/bare-wt" ]; then
  ok "bare repo worktree"; else bad "bare repo worktree rc=$rc $out"; fi

git -C "$S/repo" worktree add -q -b noid "$S/wt/noid" main
mkdir -p "$S/home"
out=$(cd "$S/wt/noid" && env -u GIT_AUTHOR_NAME -u GIT_AUTHOR_EMAIL -u GIT_COMMITTER_NAME \
      -u GIT_COMMITTER_EMAIL HOME="$S/home" XDG_CONFIG_HOME="$S/home/.config" GIT_CONFIG_NOSYSTEM=1 \
      "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'user.email' <<<"$out" && [ ! -e "$Z_AGENT_CONTEXT/workspaces/repo/noid" ]; then
  ok "rejects missing git identity before creating files"; else bad "missing identity rc=$rc $out"; fi

# * in a worktree name stays literal in pathspecs, so a sibling's unsaved edit stays out of its commits.
R=$Z_AGENT_CONTEXT/workspaces/repo
echo "unsaved-a" >> "$R/wt-a/HANDOFF.md"
git -C "$S/repo" worktree add -q -b wt-star "$S/wt/wt-*" main
out=$(cd "$S/wt/wt-*" && "$BIN/ctx-init" 2>&1); rc=$?
boot=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
# An old updated date makes a stamp prompted by the sibling's HANDOFF change show up in the save.
sed 's/^updated: .*/updated: 2000-01-01/' "$R/wt-*/HANDOFF.md" > "$S/h.tmp" && mv "$S/h.tmp" "$R/wt-*/HANDOFF.md" \
  && git -C "$Z_AGENT_CONTEXT" commit -q -m old -- ":(literal)workspaces/repo/wt-*/HANDOFF.md"
echo x >> "$R/wt-*/TODO.md"
out2=$(cd "$S/wt/wt-*" && "$BIN/ctx-save" "star save" 2>&1); rc2=$?
save=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && grep -qxF 'workspaces/repo/wt-*/HANDOFF.md' <<<"$boot" && ! grep -q 'wt-a/' <<<"$boot" \
   && [ "$save" = "workspaces/repo/wt-*/TODO.md" ] \
   && [ "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/wt-a/HANDOFF.md)" = " M workspaces/repo/wt-a/HANDOFF.md" ]; then
  ok "* in a worktree name keeps a sibling's unsaved edit out of its commits"
else bad "glob name rc=$rc/$rc2 boot=[$boot] save=[$save] $out $out2"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- workspaces/repo/wt-a/HANDOFF.md

# A bootstrap in an existing workspace leaves another session's workspace-level edits and new files uncommitted.
echo "other session" >> "$R/AGENTS.md" && echo draft > "$R/NOTES.md"
git -C "$S/repo" worktree add -q -b wt-e "$S/wt/wt-e" main
out=$(cd "$S/wt/wt-e" && "$BIN/ctx-init" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
st=$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/AGENTS.md workspaces/repo/NOTES.md)
if [ $rc -eq 0 ] && grep -qx 'workspaces/repo/wt-e/HANDOFF.md' <<<"$files" && ! grep -qv '^workspaces/repo/wt-e/' <<<"$files" \
   && [ "$st" = " M workspaces/repo/AGENTS.md"$'\n'"?? workspaces/repo/NOTES.md" ]; then
  ok "bootstrap leaves other sessions' workspace-level files uncommitted"; else bad "bootstrap sweep rc=$rc files=[$files] st=[$st] $out"; fi

# {{WORKTREE}} HOME prefix boundary and symlinked HOME
mkdir -p "$S/h" "$S/hx" "$S/hreal"
ln -s "$S/hreal" "$S/hlink"
git -C "$S/repo" worktree add -q -b wt-pfx "$S/hx/wt-pfx" main
out=$(cd "$S/hx/wt-pfx" && HOME="$S/h" "$BIN/ctx-init" 2>&1); rc=$?
wt_line=$(grep -E '^[[:space:]]*- ' "$(HOME="$S/h" python3 "$BIN/_ctx_links.py" get "$S/hx/wt-pfx" worktree)/HANDOFF.md" | head -1)
if [ $rc -eq 0 ] && grep -qF ": $S/hx/wt-pfx" <<<"$wt_line" && ! grep -qF '~x/' <<<"$wt_line"; then
  ok "{{WORKTREE}} does not corrupt sibling path sharing HOME prefix"
else
  bad "WORKTREE prefix rc=$rc line=[$wt_line] $out"
fi
git -C "$S/repo" worktree add -q -b wt-sym "$S/hreal/wt-sym" main
out=$(cd "$S/hreal/wt-sym" && HOME="$S/hlink" "$BIN/ctx-init" 2>&1); rc=$?
wt_line=$(grep -E '^[[:space:]]*- ' "$(HOME="$S/hlink" python3 "$BIN/_ctx_links.py" get "$S/hreal/wt-sym" worktree)/HANDOFF.md" | head -1)
if [ $rc -eq 0 ] && grep -qF ": ~/wt-sym" <<<"$wt_line"; then
  ok "{{WORKTREE}} resolves symlinked HOME to ~/"
else
  bad "WORKTREE symlink HOME rc=$rc line=[$wt_line] $out"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
