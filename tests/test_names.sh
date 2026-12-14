#!/usr/bin/env bash
# Test path-based workspace naming, collision suffixes, and symlinked workspace safety.
#
# Usage  tests/test_names.sh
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
mkdir -p "$HOME" "$W"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
mkrepo() { git init -q -b main "$1" && git -C "$1" commit -q --allow-empty -m init; }
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }

name_of() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import _ctx_core; p = _ctx_core.load_paths(quiet_overrides=True); print(_ctx_core.path_workspace(sys.argv[2], p.ws_root))' "$BIN" "$1" 2>"$S/name.err"; }
check_name() {
  local got
  got=$(name_of "$1")
  if [ "$got" = "$2" ]; then ok "name: $3"; else bad "name: $3 expected=[$2] got=[$got] $(cat "$S/name.err")"; fi
}

# Naming rules
check_name "$HOME/dev/my-app" dev-my-app 'slashes under ~ become hyphens'
check_name "$HOME/.config/nvim" config-nvim 'leading dot is stripped'
check_name "$HOME/dev/my proj/äö" dev-my_proj-__ 'non-ASCII and spaces become underscores'
check_name "$S/tmp/scratch" "$(printf %s "${S#/}" | tr / -)-tmp-scratch" 'paths outside ~ drop leading slash'
for p in "$HOME" /; do
  got=$(name_of "$p"); rc=$?
  if [ $rc -ne 0 ] && [ -z "$got" ] && grep -q 'cannot derive workspace name' "$S/name.err"; then
    ok "name: rejects $p"; else bad "name: reject $p rc=$rc [$got] $(cat "$S/name.err")"; fi
done

# Collision suffix
mkrepo "$HOME/dev/my-project"
mkrepo "$HOME/dev-my/project"
git -C "$HOME/dev/my-project" worktree add -q -b a "$S/wt/a" main
git -C "$HOME/dev-my/project" worktree add -q -b b "$S/wt/b" main
git -C "$HOME/dev-my/project" worktree add -q -b b2 "$S/wt/b2" main
for w in a b b2; do
  (cd "$S/wt/$w" && "$BIN/ctx-init" >"$S/init.out" 2>&1) || bad "ctx-init $w $(cat "$S/init.out")"
done
la=$(python3 "$BIN/_ctx_links.py" get "$S/wt/a" worktree)
lb=$(python3 "$BIN/_ctx_links.py" get "$S/wt/b" worktree)
lb2=$(python3 "$BIN/_ctx_links.py" get "$S/wt/b2" worktree)
if [ "$la" = "$W/dev-my-project/a" ] && [ "$lb" = "$W/dev-my-project-2/b" ] && [ "$lb2" = "$W/dev-my-project-2/b2" ] \
   && grep -qF '"path": "~/dev/my-project"' "$W/dev-my-project/workspace.json" \
   && grep -qF '"path": "~/dev-my/project"' "$W/dev-my-project-2/workspace.json"; then
  ok "colliding name gets -2 and resolves consistently"; else bad "collision a=[$la] b=[$lb] b2=[$lb2]"; fi
if [ -z "$(data_status)" ] \
   && git -C "$Z_AGENT_CONTEXT" ls-files --error-unmatch workspaces/dev-my-project-2/workspace.json >/dev/null 2>&1; then
  ok "workspace.json is committed with bootstrap"; else bad "workspace.json commit [$(data_status)]"; fi

mkdir "$W/dev-orphan"
check_name "$HOME/dev/orphan" dev-orphan-2 'directory without workspace.json is skipped'
rmdir "$W/dev-orphan"

# Symlinked workspace names resolve to real paths and are skipped during traversal
mkrepo "$HOME/dev/moved"
git -C "$HOME/dev/moved" worktree add -q -b m "$S/wt/m" main
mkdir -p "$W/dev-moved/m/history" "$W/dev-moved/_archive/old/history"
printf '{"path": "~/dev/moved", "main_branch": "main"}\n' > "$W/dev-moved/workspace.json"
printf -- '---\nbranch: m\nstatus: active\nupdated: 2000-01-01\n---\n' > "$W/dev-moved/m/HANDOFF.md"
printf '# d\n\n## ★ Impact: moved-impact\n\n- KR: hygiene\n' > "$W/dev-moved/m/history/2026-01-01-x.md"
printf '# d\n' > "$W/dev-moved/_archive/old/history/2026-01-01-x.md"
ln -s dev-moved "$W/moved"
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m migrated
python3 "$BIN/_ctx_links.py" set "$S/wt/m" worktree moved "$W/moved/m"

echo note >> "$W/moved/m/HANDOFF.md"
out=$(cd "$S/wt/m" && "$BIN/ctx-save" "via symlink" 2>&1); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "dev-moved/m: via symlink" ] \
   && [ "$files" = "workspaces/dev-moved/m/HANDOFF.md" ] && [ -z "$(data_status)" ]; then
  ok "saves edits through workspace symlink under real path"
else bad "symlink save rc=$rc msg=$(last_msg) files=[$files] dirty=[$(data_status)] $out"; fi

echo extra >> "$W/dev-moved/_archive/old/history/2026-01-01-x.md"
out=$(cd /tmp && "$BIN/ctx-save" --archived moved/old "backfill" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "dev-moved/old: backfill" ] && [ -z "$(data_status)" ]; then
  ok "save --archived resolves workspace symlink to real path"; else bad "save --archived symlink rc=$rc msg=$(last_msg) $out"; fi

check_name "$HOME/moved" moved-2 'symlink name counts as occupied'

out=$(cd /tmp && "$BIN/ctx-impact" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^★ Impact 1 ' <<<"$out"; then
  ok "ctx-impact does not double-count workspace symlinks"; else bad "ctx-impact rc=$rc $out"; fi

out=$(cd /tmp && "$BIN/ctx-setup" 2>&1)
if grep -qxF 'OK   workspace dev-moved -> ~/dev/moved' <<<"$out" \
   && grep -qxF 'OK   workspace dev-my-project-2 -> ~/dev-my/project' <<<"$out" \
   && ! grep -q 'workspace moved ' <<<"$out"; then
  ok "ctx-setup reports each real workspace and skips symlinks"; else bad "ctx-setup $out"; fi

out=$(cd /tmp && "$BIN/ctx-archive" -w moved m --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "dev-moved/m: archive (abandoned)" ] && [ -d "$W/dev-moved/_archive/m" ] \
   && [ ! -e "$S/wt/m/.git" ] && [ -z "$(python3 "$BIN/_ctx_links.py" get "$S/wt/m" worktree)" ] && [ -z "$(data_status)" ]; then
  ok "ctx-archive -w resolves symlinked workspace name and detaches worktree"
else bad "ctx-archive symlink rc=$rc msg=$(last_msg) dirty=[$(data_status)] $out"; fi

# Reject ~ itself as a main repo
H2=$S/h2
mkrepo "$H2"
git -C "$H2" worktree add -q -b hw "$S/wt/hw" main
before=$(ls -A "$W")
out=$(cd "$S/wt/hw" && HOME=$H2 "$BIN/ctx-init" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'cannot derive workspace name' <<<"$out" && [ ! -e "$S/wt/hw/.agent-context" ] \
   && [ "$(ls -A "$W")" = "$before" ]; then
  ok "rejects ~ as main repo"; else bad "reject ~ rc=$rc $out"; fi

# NFC and NFD path normalization
NFC_PATH=$(python3 -c 'import sys; sys.stdout.write(sys.argv[1] + "/dev/caf\u00e9")' "$HOME")
NFD_PATH=$(python3 -c 'import sys; sys.stdout.write(sys.argv[1] + "/dev/cafe\u0301")' "$HOME")
check_name "$NFC_PATH" dev-caf_ 'NFC non-ASCII path normalizes to dev-caf_'
check_name "$NFD_PATH" dev-caf_ 'NFD non-ASCII path normalizes to same dev-caf_'
mkdir -p "$W/dev-caf_"
python3 -c 'import json, sys; json.dump({"path": "~/dev/caf\u00e9", "main_branch": "main"}, open(sys.argv[1], "w"), ensure_ascii=False)' "$W/dev-caf_/workspace.json"
check_name "$NFD_PATH" dev-caf_ 'NFD path matches existing NFC workspace.json owner'
python3 -c 'import json, sys; json.dump({"path": "~/dev/cafe\u0301", "main_branch": "main"}, open(sys.argv[1], "w"), ensure_ascii=False)' "$W/dev-caf_/workspace.json"
check_name "$NFC_PATH" dev-caf_ 'NFC path matches existing NFD workspace.json owner'

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
