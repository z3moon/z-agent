#!/usr/bin/env bash
# Test ctx-workspace, ctx-lessons, ctx-status expired lessons, and ctx-save --lesson.
#
# Usage  tests/test_workspace.sh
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
CANARY="canary-7f3a"

mkdir -p "$Z_AGENT_CONTEXT/workspaces/repo"
printf '# demo\n\n- %s\n' "$CANARY" > "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md"
printf '{"path": "~/repo", "main_branch": "main"}\n' > "$Z_AGENT_CONTEXT/workspaces/repo/workspace.json"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m seed

git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init
WT="$S/wt/wt-a"
git -C "$S/repo" worktree add -q -b wt-a "$WT" main
(cd "$WT" && "$BIN/ctx-init" >/dev/null 2>&1)

LS="$Z_AGENT_CONTEXT/workspaces/repo/_lessons"; mkdir -p "$LS"
printf -- '---\nid: L1\napplies_if: always\n---\n# lesson-xyz\n\nlesson body\n' > "$LS/L1-x.md"

out=$(cd "$WT" && "$BIN/ctx-workspace" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^--- workspace AGENTS.md' <<<"$out" && grep -q "$CANARY" <<<"$out" \
   && grep -q '^### L1 lesson-xyz · applies$' <<<"$out" && grep -q '^lesson body$' <<<"$out"; then
  ok "ctx-workspace output"; else bad "ctx-workspace rc=$rc $out"; fi

# Main checkout with an existing workspace resolves workspace commands without creating a link.
printf -- '---\nid: L0t\napplies_if:\n  - tree_has: no/such/path\n---\n# main-tree-check\n\nx\n' > "$LS/L0t-tree.md"
out=$(cd "$S/repo" && "$BIN/ctx-workspace" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^--- workspace AGENTS.md' <<<"$out" && grep -q "$CANARY" <<<"$out" \
   && grep -q '^### L1 lesson-xyz · applies$' <<<"$out" && grep -q '^- L0t main-tree-check (false' <<<"$out" \
   && [ ! -e "$S/repo/.agent-context" ] && [ ! -L "$S/repo/.agent-context" ]; then
  ok "ctx-workspace resolves existing workspace and evaluates tree conditions from main checkout"; else bad "main checkout workspace rc=$rc $out"; fi

out_l=$(cd "$S/repo" && "$BIN/ctx-lessons" 2>&1); rc_l=$?
rm -f "$LS/L0t-tree.md"
head_before=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
printf -- '---\nid: L0\napplies_if: always\n---\n# main-lesson\n\nbody\n' > "$LS/L0-main.md"
out_s=$(cd "$S/repo" && "$BIN/ctx-save" --lesson L0-main.md "add L0 from main" 2>&1); rc_s=$?
saved_l=$(git -C "$Z_AGENT_CONTEXT" log -1 --name-only --format=)
if [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" != "$head_before" ]; then
  git -C "$Z_AGENT_CONTEXT" reset -q --hard "$head_before"
fi
rm -f "$LS/L0-main.md"
if [ $rc_l -eq 0 ] && grep -q '^### L1 lesson-xyz · applies$' <<<"$out_l" && grep -q '^- L0t main-tree-check (false' <<<"$out_l" \
   && [ $rc_s -eq 0 ] && [ "$saved_l" = "workspaces/repo/_lessons/L0-main.md" ] \
   && [ ! -e "$S/repo/.agent-context" ] && [ ! -L "$S/repo/.agent-context" ]; then
  ok "ctx-lessons and ctx-save --lesson work from main checkout"; else bad "main checkout lessons rc=$rc_l/$rc_s saved=[$saved_l] $out_l | $out_s"; fi

# A git repo without workspace.json and a non-git directory still fail.
git init -q -b main "$S/no-ws" && git -C "$S/no-ws" commit -q --allow-empty -m init
out_nows=$(cd "$S/no-ws" && "$BIN/ctx-workspace" 2>&1); rc_nows=$?
mkdir -p "$S/plain"
out_plain=$(cd "$S/plain" && "$BIN/ctx-workspace" 2>&1); rc_plain=$?
if [ $rc_nows -ne 0 ] && grep -q 'no workspace found for repository' <<<"$out_nows" \
   && [ $rc_plain -ne 0 ] && grep -q 'not a linked worktree' <<<"$out_plain"; then
  ok "rejects repo without workspace and non-git dir"; else bad "reject rc=$rc_nows/$rc_plain $out_nows | $out_plain"; fi

mv "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md" "$S/agents.bak"
out=$(cd "$WT" && "$BIN/ctx-workspace" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^(none)$' <<<"$out"; then
  ok "missing AGENTS.md prints (none)"; else bad "missing AGENTS.md rc=$rc $out"; fi
mv "$S/agents.bak" "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md"

out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && ! grep -q "$CANARY" <<<"$out" && ! grep -q '^--- Expired lesson candidates' <<<"$out"; then
  ok "ctx-status omits workspace AGENTS.md"; else bad "ctx-status rc=$rc $out"; fi

printf -- '---\nid: L2\napplies_if:\n  - tree_has: no/such/path\n---\n# gone-lesson\n\nx\n' > "$LS/L2-y.md"
out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^--- Expired lesson candidates' <<<"$out" && grep -q 'L2 gone-lesson' <<<"$out"; then
  ok "prints expired lesson candidates"; else bad "expired lessons rc=$rc $out"; fi

out=$(cd "$WT" && "$BIN/ctx-lessons" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'L1 lesson-xyz · applies' <<<"$out" && grep -q '^- L2 gone-lesson (false' <<<"$out"; then
  ok "ctx-lessons"; else bad "ctx-lessons rc=$rc $out"; fi

out=$(cd "$WT" && "$BIN/ctx-save" --lesson L1-x.md "add L1" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" log -1 --name-only --format=)
other=$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/_lessons/L2-y.md)
bad_out=$(cd "$WT" && "$BIN/ctx-save" --lesson ../AGENTS.md 2>&1); bad_rc=$?
if [ $rc -eq 0 ] && [ "$files" = "workspaces/repo/_lessons/L1-x.md" ] && [ "$other" = "?? workspaces/repo/_lessons/L2-y.md" ] \
   && [ $bad_rc -ne 0 ]; then
  ok "ctx-save --lesson isolates scope"; else bad "ctx-save --lesson rc=$rc files=[$files] other=[$other] bad=$bad_rc $out"; fi

# Glob characters are refused, so approving one lesson cannot commit others.
echo draft >> "$LS/L1-x.md"
head=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
good=1
for g in 'L*' 'L?-x.md' 'L[12]-x.md' 'L1-x.m\d'; do
  o=$(cd "$WT" && "$BIN/ctx-save" --lesson "$g" "glob" 2>&1) && { good=0; echo "  accepted $g: $o"; }
  grep -q 'glob characters' <<<"$o" || { good=0; echo "  $g refused without naming glob characters: $o"; }
done
st=$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/_lessons)
if [ $good -eq 1 ] && [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" = "$head" ] \
   && [ "$st" = " M workspaces/repo/_lessons/L1-x.md"$'\n'"?? workspaces/repo/_lessons/L2-y.md" ]; then
  ok "ctx-save --lesson refuses glob characters"; else bad "ctx-save --lesson glob st=[$st]"; fi

# --workspace commits user-approved workspace-level edits with the current context only.
git -C "$S/repo" worktree add -q -b wt-b "$S/wt/wt-b" main && (cd "$S/wt/wt-b" && "$BIN/ctx-init" >/dev/null 2>&1)
R=$Z_AGENT_CONTEXT/workspaces/repo
echo approved >> "$R/AGENTS.md" && echo x >> "$R/wt-a/TODO.md" && echo sibling >> "$R/wt-b/HANDOFF.md"
out=$(cd "$WT" && "$BIN/ctx-save" --workspace "approve AGENTS.md" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$(git -C "$Z_AGENT_CONTEXT" log -1 --format=%s)" = "repo/wt-a: approve AGENTS.md" ] \
   && [ "$files" = "workspaces/repo/AGENTS.md"$'\n'"workspaces/repo/wt-a/TODO.md" ]; then
  ok "ctx-save --workspace commits a workspace AGENTS.md edit with the current context"; else bad "--workspace rc=$rc files=[$files] $out"; fi
st=$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo)
if [ "$(wc -l <<<"$st")" -eq 3 ] && grep -qxF ' M workspaces/repo/wt-b/HANDOFF.md' <<<"$st" \
   && grep -qxF ' M workspaces/repo/_lessons/L1-x.md' <<<"$st" && grep -qxF '?? workspaces/repo/_lessons/L2-y.md' <<<"$st"; then
  ok "ctx-save --workspace leaves a sibling context and _lessons/ alone"; else bad "--workspace left st=[$st]"; fi

# A workspace file named wt-* stays literal, and an ignored one is skipped because git add refuses it.
echo '*~' >> "$Z_AGENT_CONTEXT/.git/info/exclude" && echo bak > "$R/AGENTS.md~"
echo note > "$R/wt-*" && echo y >> "$R/wt-a/TODO.md"
out=$(cd "$WT" && "$BIN/ctx-save" --workspace "add note" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$files" = "workspaces/repo/wt-*"$'\n'"workspaces/repo/wt-a/TODO.md" ] \
   && [ "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/wt-b)" = " M workspaces/repo/wt-b/HANDOFF.md" ]; then
  ok "ctx-save --workspace keeps a glob-character file name literal and skips ignored files"
else bad "--workspace glob name rc=$rc files=[$files] $out"; fi

# A commit that touches only workspace files must not carry the context name.
echo only >> "$R/AGENTS.md"
out=$(cd "$WT" && "$BIN/ctx-save" --workspace "workspace only" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$(git -C "$Z_AGENT_CONTEXT" log -1 --format=%s)" = "repo: workspace only" ] \
   && [ "$files" = "workspaces/repo/AGENTS.md" ]; then
  ok "ctx-save --workspace names only the workspace when the context has no changes"
else bad "--workspace only rc=$rc files=[$files] $(git -C "$Z_AGENT_CONTEXT" log -1 --format=%s) $out"; fi

printf -- '---\nid: L3\napplies_if: always\n---\n# bad-bytes\n\ncaf\xe9 latin-1\n' > "$LS/L3-bad.md"
ln -s /no/such/lesson.md "$LS/L4-broken.md"
ws_out=$(cd "$WT" && "$BIN/ctx-workspace" 2>&1); ws_rc=$?
st_out=$(cd "$WT" && "$BIN/ctx-start" --session s-bad-lesson 2>&1); st_rc=$?
hk_out=$(printf '{"conversationId":"s-bad-hook","workspacePaths":["%s"]}' "$WT" | "$BIN/ctx-hook" antigravity 2>&1); hk_rc=$?
stat_out=$(cd "$WT" && "$BIN/ctx-status" 2>&1); stat_rc=$?
if [ $ws_rc -eq 0 ] && grep -q '^### L1 lesson-xyz · applies$' <<<"$ws_out" \
   && grep -q '^### L3 bad-bytes · applies$' <<<"$ws_out" \
   && grep -q '^### L4-broken L4-broken\.md · unverified (parse error:' <<<"$ws_out" \
   && [ $st_rc -eq 0 ] && grep -q '^### L1 lesson-xyz · applies$' <<<"$st_out" \
   && [ $hk_rc -eq 0 ] && grep -qF '[z-agent hook]' <<<"$hk_out" && grep -qF 'L1 lesson-xyz' <<<"$hk_out" \
   && [ $stat_rc -eq 0 ] && grep -q 'L2 gone-lesson' <<<"$stat_out"; then
  ok "bad lesson files keep ctx-workspace, ctx-start, ctx-hook, and ctx-status working"
else
  bad "bad lessons e2e ws=$ws_rc st=$st_rc hk=$hk_rc stat=$stat_rc hk_out=[$hk_out] ws_out=[$ws_out]"
fi
rm -f "$LS/L3-bad.md" "$LS/L4-broken.md"

# ctx-start lesson caching and budget
mkdir -p "$S/repo/tools" && printf 'match-token\n' > "$S/repo/tools/check.txt"
git -C "$S/repo" add -A && git -C "$S/repo" commit -q -m "add check"
git -C "$WT" merge -q --ff-only main
printf -- '---\nid: L5\napplies_if:\n  - tree_grep: match-token in tools/check.txt\n---\n# grep-once\n\nbody\n' > "$LS/L5-grep.md"
REAL_GIT=$(command -v git)
mkdir -p "$S/gbin"
cat > "$S/gbin/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  if [ "\$a" = grep ]; then
    echo grep >> "$S/start-grep.log"
    [ -z "\${FAKE_GREP_SLEEP-}" ] || sleep "\$FAKE_GREP_SLEEP"
    break
  fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$S/gbin/git"
rm -f "$S/start-grep.log"
out=$(cd "$WT" && PATH="$S/gbin:$PATH" "$BIN/ctx-start" --session s-grep-1 2>&1); rc=$?
gcnt=$(wc -l < "$S/start-grep.log" 2>/dev/null | tr -d ' ')
if [ $rc -eq 0 ] && [ "$gcnt" = "1" ] && grep -q '^### L5 grep-once · applies$' <<<"$out" \
   && ! grep -q 'L5 grep-once (false' <<<"$out"; then
  ok "ctx-start evaluates unchanged tree_grep once across workspace and status"
else
  bad "ctx-start tree_grep once rc=$rc gcnt=[$gcnt] $out"
fi
printf 'other-text\n' > "$S/repo/tools/check.txt"
git -C "$S/repo" commit -q -am "fix on main"
rm -f "$S/start-grep.log"
out=$(cd "$WT" && PATH="$S/gbin:$PATH" "$BIN/ctx-start" --session s-grep-2 2>&1); rc=$?
gcnt=$(wc -l < "$S/start-grep.log" 2>/dev/null | tr -d ' ')
if [ $rc -eq 0 ] && [ "$gcnt" = "2" ] && grep -q '^### L5 grep-once · applies$' <<<"$out" \
   && grep -q 'L5 grep-once (false `tree_grep: match-token in tools/check.txt`)' <<<"$out"; then
  ok "ctx-start re-evaluates tree_grep on main when file blob differs from HEAD"
else
  bad "ctx-start tree_grep changed rc=$rc gcnt=[$gcnt] $out"
fi
printf -- '---\nid: L6\napplies_if:\n  - tree_grep: slow-2 in tools/check.txt\n---\n# grep-two\n\nbody\n' > "$LS/L6-grep2.md"
rm -f "$S/start-grep.log"
t0=$(date +%s)
out=$(cd "$WT" && PATH="$S/gbin:$PATH" FAKE_GREP_SLEEP=3 CTX_LESSON_TIMEOUT=1.0 CTX_LESSON_BUDGET=1.0 \
      CTX_SESSION_DETACH=1 "$BIN/ctx-start" --session s-grep-3 2>&1); rc=$?
t1=$(date +%s)
gcnt=0
[ -f "$S/start-grep.log" ] && gcnt=$(wc -l < "$S/start-grep.log" | tr -d ' ')
if [ $rc -eq 0 ] && [ $((t1 - t0)) -le 3 ] && [ "$gcnt" = "1" ] \
   && grep -q 'L5 grep-once · unverified (git grep timed out)' <<<"$out" \
   && grep -q 'L6 grep-two · unverified (lesson evaluation timed out)' <<<"$out"; then
  ok "ctx-start shares lesson time budget across workspace and status (${gcnt} grep call)"
else
  bad "ctx-start slow grep budget rc=$rc dt=$((t1 - t0))s gcnt=[$gcnt] $out"
fi
rm -f "$LS/L5-grep.md" "$LS/L6-grep2.md"

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
