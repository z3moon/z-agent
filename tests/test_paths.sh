#!/usr/bin/env bash
# Test _ctx-lib.sh path resolution and extension contract, ctx-setup (--context, --strategy, --install, --test), and rev-parse absolute paths.
#
# Usage  tests/test_paths.sh
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY AGENT_CONTEXT_DATA AGENT_CONTEXT_STRATEGY AGENT_CONTEXT_ROOT CTX_STRATEGY
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
export HOME=$S/home XDG_CONFIG_HOME=$S/home/.config GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME"
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

mkcode() {
  mkdir -p "$1"
  cp -R "$SRC/bin" "$SRC/rules" "$SRC/skills" "$SRC/.githooks" "$SRC"/_template_* "$1/"
}
where() { bash -c 'source "$1/bin/_ctx-lib.sh" && printf "%s\n%s\n" "$CTX_DATA" "$CTX_STRATEGY"' _ "$1"; }
context_of() { awk '$1 == "context" { print $2; exit }' <<<"$1"; }

# Path resolution
C1=$S/c1; mkcode "$C1"
out=$(where "$C1" 2>"$S/err")
if [ "$out" = "$C1"$'\n'"$C1/.strategy" ] && [ ! -s "$S/err" ]; then
  ok "without symlinks context defaults to code repo"; else bad "no symlinks [$out] $(cat "$S/err")"; fi

mkdir -p "$S/d1"; ln -s ../d1 "$C1/.context"
out=$(where "$C1" 2>&1)
if [ "$(sed -n 1p <<<"$out")" = "$S/d1" ]; then
  ok "resolves .context symlink to real path"; else bad ".context symlink [$out]"; fi

out=$(Z_AGENT_CONTEXT=$S/ov Z_AGENT_STRATEGY=$S/ovs where "$C1" 2>"$S/err")
if [ "$out" = "$S/ov"$'\n'"$S/ovs" ] && grep -q Z_AGENT_CONTEXT "$S/err" && grep -q Z_AGENT_STRATEGY "$S/err"; then
  ok "announces and applies test overrides"; else bad "override [$out] $(cat "$S/err")"; fi

out=$(AGENT_CONTEXT_ROOT=$S/old AGENT_CONTEXT_DATA=$S/dold AGENT_CONTEXT_STRATEGY=$S/sold CTX_STRATEGY=$S/olds where "$C1" 2>"$S/err")
if [ "$out" = "$S/d1"$'\n'"$C1/.strategy" ] && grep -q AGENT_CONTEXT_ROOT "$S/err" && grep -q AGENT_CONTEXT_DATA "$S/err" && grep -q CTX_STRATEGY "$S/err"; then
  ok "warns and ignores retired env vars"; else bad "retired env [$out] $(cat "$S/err")"; fi

C2=$S/c2; mkcode "$C2"; ln -s "$S/gone" "$C2/.context"
out=$(where "$C2" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'broken symlink' <<<"$out"; then
  ok "stops on broken .context symlink"; else bad "broken .context rc=$rc [$out]"; fi
out=$("$C2/bin/ctx-setup" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q '^FAIL .*\.context' <<<"$out" && grep -q '^OK   bash' <<<"$out"; then
  ok "ctx-setup reports broken .context as FAIL"; else bad "setup broken .context rc=$rc $out"; fi

REPO="${CTX_TEST_REPO:-$SRC}"
if git -C "$REPO" check-ignore -q .context && git -C "$REPO" check-ignore -q .strategy; then
  ok ".context and .strategy are gitignored"; else bad "missing /.context or /.strategy in .gitignore"; fi

# ctx-setup --context / --strategy
C3=$S/c3; mkcode "$C3"
out=$("$C3/bin/ctx-setup" --context "$S/new" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -d "$S/new/.git" ] && [ "$(readlink "$C3/.context")" = "$S/new" ] \
   && [ "$(context_of "$out")" = "$S/new" ]; then
  ok "--context creates and git-inits missing directory"; else bad "--context new rc=$rc $out"; fi
out=$("$C3/bin/ctx-setup" --context "$S/new" 2>&1); rc=$?
if [ $rc -eq 0 ] && ! grep -q '^FIX' <<<"$out"; then
  ok "--context is idempotent on rerun"; else bad "--context idempotent rc=$rc $out"; fi

git init -q "$S/old" && git -C "$S/old" commit -q --allow-empty -m keep
out=$("$C3/bin/ctx-setup" --context "$S/old" 2>&1); rc=$?
if [ $rc -ne 0 ] && [ "$(readlink "$C3/.context")" = "$S/new" ]; then
  ok "--context refuses to overwrite live symlink to another path"; else bad "--context protect link rc=$rc $out"; fi

C4=$S/c4; mkcode "$C4"
out=$("$C4/bin/ctx-setup" --context "$S/old" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(git -C "$S/old" log --format=%s)" = keep ] && [ "$(readlink "$C4/.context")" = "$S/old" ]; then
  ok "--context uses existing git repo intact"; else bad "--context existing repo rc=$rc $out"; fi

C5=$S/c5; mkcode "$C5"
mkdir -p "$S/junk" && echo x > "$S/junk/f"
out=$("$C5/bin/ctx-setup" --context "$S/junk" 2>&1); rc=$?
if [ $rc -ne 0 ] && [ ! -e "$C5/.context" ] && [ ! -e "$S/junk/.git" ]; then
  ok "--context rejects non-empty non-git directory"; else bad "--context junk rc=$rc $out"; fi

out=$("$C2/bin/ctx-setup" --context "$S/moved" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$C2/.context")" = "$S/moved" ]; then
  ok "--context replaces broken symlink"; else bad "--context broken link rc=$rc $out"; fi

git init -q -b main "$S/strat"
mkdir -p "$S/strat/okr"
printf -- '---\nas_of: 2026-01-01\nreview_by: 9999-12-31\n---\n\n## Focus This Quarter\n\n- KR7 via symlink\n' > "$S/strat/STRATEGY.md"
out=$("$C4/bin/ctx-setup" --strategy "$S/strat" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$C4/.strategy")" = "$S/strat" ] && grep -q 'strategy layer active' <<<"$out"; then
  ok "--strategy links existing strategy git repo"; else bad "--strategy rc=$rc $out"; fi
out=$("$C4/bin/ctx-setup" --strategy "$S/other-strat" 2>&1); rc=$?
if [ $rc -ne 0 ] && [ "$(readlink "$C4/.strategy")" = "$S/strat" ] && [ ! -e "$S/other-strat" ]; then
  ok "--strategy refuses to overwrite live symlink without creating target dir"; else bad "--strategy protect rc=$rc $out"; fi

# ctx-setup path validation (overlap, code repo, unrelated repo, ~user, non-git hint)
C_VAL=$S/c_val; mkcode "$C_VAL"
git init -q -b main "$C_VAL" && git -C "$C_VAL" add -A && git -C "$C_VAL" commit -q -m init
out=$("$C_VAL/bin/ctx-setup" --context "$S/shared-cs" --strategy "$S/shared-cs" 2>&1); rc=$?
if [ $rc -ne 0 ] && [ ! -e "$S/shared-cs" ] && [ ! -L "$C_VAL/.context" ] && [ ! -L "$C_VAL/.strategy" ]; then
  ok "rejects --context and --strategy pointing to the same path"; else bad "same path rc=$rc $out"; fi

out=$("$C_VAL/bin/ctx-setup" --context "$S/nest-cs" --strategy "$S/nest-cs/sub" 2>&1); rc=$?
out2=$("$C_VAL/bin/ctx-setup" --context "$S/nest-cs/sub" --strategy "$S/nest-cs" 2>&1); rc2=$?
if [ $rc -ne 0 ] && [ $rc2 -ne 0 ] && [ ! -e "$S/nest-cs" ] && [ ! -L "$C_VAL/.context" ] && [ ! -L "$C_VAL/.strategy" ]; then
  ok "rejects nested --context and --strategy paths"; else bad "nested rc=$rc/$rc2 $out ---- $out2"; fi

out=$("$C_VAL/bin/ctx-setup" --context "$C_VAL" 2>&1); rc=$?
out2=$("$C_VAL/bin/ctx-setup" --context "$C_VAL/sub-ctx" 2>&1); rc2=$?
out3=$("$C_VAL/bin/ctx-setup" --strategy "$C_VAL" 2>&1); rc3=$?
if [ $rc -ne 0 ] && [ $rc2 -ne 0 ] && [ $rc3 -ne 0 ] && [ ! -e "$C_VAL/sub-ctx" ] \
   && [ ! -L "$C_VAL/.context" ] && [ ! -L "$C_VAL/.strategy" ]; then
  ok "rejects --context or --strategy overlapping the code repo"; else bad "code overlap rc=$rc/$rc2/$rc3 $out ---- $out2 ---- $out3"; fi

git init -q -b main "$S/app-repo" && echo hi > "$S/app-repo/README.md" \
  && git -C "$S/app-repo" add README.md && git -C "$S/app-repo" commit -q -m init
out=$("$C_VAL/bin/ctx-setup" --context "$S/app-repo" 2>&1); rc=$?
out2=$("$C_VAL/bin/ctx-setup" --strategy "$S/app-repo" 2>&1); rc2=$?
out3=$("$C_VAL/bin/ctx-setup" --context "$S/app-repo/new-sub" 2>&1); rc3=$?
if [ $rc -ne 0 ] && [ $rc2 -ne 0 ] && [ $rc3 -ne 0 ] && [ ! -e "$S/app-repo/new-sub" ] \
   && [ ! -L "$C_VAL/.context" ] && [ ! -L "$C_VAL/.strategy" ]; then
  ok "rejects unrelated existing git repos and subdirectories inside them"; else bad "unrelated repo rc=$rc/$rc2/$rc3 $out ---- $out2 ---- $out3"; fi

out=$(cd "$S" && "$C_VAL/bin/ctx-setup" --context '~nobody/ctx' 2>&1); rc=$?
out2=$("$C_VAL/bin/ctx-setup" --context '' 2>&1); rc2=$?
if [ $rc -ne 0 ] && [ $rc2 -ne 0 ] && [ ! -e "$S/~nobody" ] && [ ! -L "$C_VAL/.context" ]; then
  ok "rejects ~user and empty --context paths without creating directories"; else bad "tilde/empty rc=$rc/$rc2 $out ---- $out2"; fi

out=$("$C_VAL/bin/ctx-setup" --context "$S/seq-ctx" 2>&1); rc=$?
out2=$("$C_VAL/bin/ctx-setup" --strategy "$S/seq-ctx" 2>&1); rc2=$?
out3=$("$C_VAL/bin/ctx-setup" --strategy "$S/seq-ctx/strat" 2>&1); rc3=$?
if [ $rc -eq 0 ] && [ $rc2 -ne 0 ] && [ $rc3 -ne 0 ] && [ ! -e "$S/seq-ctx/strat" ] && [ ! -L "$C_VAL/.strategy" ]; then
  ok "rejects --strategy overlapping an already-linked .context"; else bad "seq overlap rc=$rc/$rc2/$rc3 $out ---- $out2 ---- $out3"; fi

C_WS=$S/c_ws; mkcode "$C_WS"
git init -q -b main "$S/ws-ctx" && mkdir -p "$S/ws-ctx/workspaces" && echo x > "$S/ws-ctx/README.md" \
  && git -C "$S/ws-ctx" add README.md && git -C "$S/ws-ctx" commit -q -m init
out=$("$C_WS/bin/ctx-setup" --context "$S/ws-ctx" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(readlink "$C_WS/.context")" = "$S/ws-ctx" ]; then
  ok "--context accepts an existing non-empty git repo containing workspaces/"; else bad "ws-ctx rc=$rc $out"; fi

C_OVL=$S/c_ovl; mkcode "$C_OVL"
ln -s "$S/seq-ctx" "$C_OVL/.context"; ln -s "$S/seq-ctx" "$C_OVL/.strategy"
out=$("$C_OVL/bin/ctx-setup" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q '^FAIL .*overlap' <<<"$out"; then
  ok "ctx-setup reports manually overlapped .context and .strategy as FAIL"; else bad "manual overlap rc=$rc $out"; fi

# Custom core.hooksPath is preserved by ctx-setup and ctx-init
C_HK=$S/c_hk; mkcode "$C_HK"
git init -q -b main "$S/hk-data" && git -C "$S/hk-data" commit -q --allow-empty -m seed
mkdir -p "$S/myhooks" && printf '#!/bin/sh\nexit 0\n' > "$S/myhooks/pre-push" && chmod +x "$S/myhooks/pre-push"
git -C "$S/hk-data" config core.hooksPath "$S/myhooks"
ln -s "$S/hk-data" "$C_HK/.context"
out=$("$C_HK/bin/ctx-setup" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(git -C "$S/hk-data" config core.hooksPath)" = "$S/myhooks" ] \
   && grep -q '^WARN core\.hooksPath is already set' <<<"$out" \
   && grep -qxF '**/00_playground/*' "$S/hk-data/.git/info/exclude"; then
  ok "ctx-setup preserves custom local core.hooksPath with WARN and still wires excludes"
else
  bad "custom local hooksPath rc=$rc hooks=$(git -C "$S/hk-data" config core.hooksPath) $out"
fi

git init -q -b main "$S/hk-app" && git -C "$S/hk-app" commit -q --allow-empty -m init
git -C "$S/hk-app" worktree add -q -b hk "$S/hk-wt" main
out_hi=$(cd "$S/hk-wt" && "$C_HK/bin/ctx-init" 2>&1); rc_hi=$?
out_hs=$(cd "$S/hk-wt" && "$C_HK/bin/ctx-status" 2>&1); rc_hs=$?
if [ $rc_hi -eq 0 ] && [ $rc_hs -eq 0 ] && [ "$(git -C "$S/hk-data" config core.hooksPath)" = "$S/myhooks" ] \
   && grep -q 'custom path' <<<"$out_hs" && ! grep -q 'Run ctx-init again' <<<"$out_hs"; then
  ok "ctx-init preserves custom core.hooksPath and ctx-status reports it accurately"
else
  bad "ctx-init custom hooksPath rc=$rc_hi/$rc_hs hooks=$(git -C "$S/hk-data" config core.hooksPath) $out_hi ---- $out_hs"
fi

H_GHK=$S/home_ghk; mkdir -p "$H_GHK"
HOME=$H_GHK git config --global core.hooksPath "$S/myhooks"
git init -q -b main "$S/ghk-data" && git -C "$S/ghk-data" commit -q --allow-empty -m seed
C_GHK=$S/c_ghk; mkcode "$C_GHK"; ln -s "$S/ghk-data" "$C_GHK/.context"
out=$(HOME=$H_GHK "$C_GHK/bin/ctx-setup" 2>&1); rc=$?
local_hk=$(HOME=$H_GHK git -C "$S/ghk-data" config --local core.hooksPath 2>/dev/null || true)
if [ $rc -eq 0 ] && [ -z "$local_hk" ] && grep -q '^WARN core\.hooksPath is already set' <<<"$out"; then
  ok "ctx-setup preserves custom global core.hooksPath without writing a local override"
else
  bad "custom global hooksPath rc=$rc local=[$local_hk] $out"
fi

mkdir -p "$S/hk-data/.githooks"
git -C "$S/hk-data" config core.hooksPath .githooks
out=$("$C_HK/bin/ctx-setup" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(git -C "$S/hk-data" config core.hooksPath)" = ".githooks" ] \
   && grep -q '^WARN core\.hooksPath is already set to \.githooks' <<<"$out"; then
  ok "ctx-setup preserves a repo's own .githooks dir when it is not a z-agent clone"
else
  bad "own .githooks rc=$rc hooks=$(git -C "$S/hk-data" config core.hooksPath) $out"
fi

# End-to-end from clean HOME via ~/.config/z-agent/.code
H=$S/home2; mkdir -p "$H"
C=$S/c6; mkcode "$C"
X=$H/.config/z-agent/.code/bin
out=$(HOME=$H "$C/bin/ctx-install" 2>&1) || bad "clean HOME install rc=$? $out"
out=$(HOME=$H "$X/ctx-setup" --context "$S/data" --strategy "$S/strat" 2>&1); rc=$?
git init -q -b main "$H/proj" && git -C "$H/proj" commit -q --allow-empty -m init
git -C "$H/proj" worktree add -q -b feat "$S/wts/feat" main
W=$S/wts/feat
D=$S/data/workspaces/proj/feat
out=$(cd "$W" && HOME=$H "$X/ctx-init" 2>&1); rc1=$?
printf 'note\n' >> "$D/HANDOFF.md"
echo tmp > "$D/00_playground/tmp.txt"; echo keep > "$D/00_playground/shared/keep.txt"
out2=$(cd "$W" && HOME=$H "$X/ctx-save" "first save" 2>&1); rc2=$?
files=$(git -C "$S/data" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ "$(cd "$W/.agent-context" && pwd -P)" = "$D" ] \
   && [ "$(git -C "$S/data" log -1 --format=%s)" = "proj/feat: first save" ] \
   && grep -qx 'workspaces/proj/feat/HANDOFF.md' <<<"$files" \
   && grep -qx 'workspaces/proj/feat/00_playground/shared/keep.txt' <<<"$files" \
   && ! grep -q tmp.txt <<<"$files" \
   && [ ! -e "$C/workspaces" ] && [ ! -e "$C/workspaces.json" ] \
   && git -C "$S/data" ls-files --error-unmatch workspaces/proj/workspace.json >/dev/null 2>&1 \
   && [ "$(git -C "$S/data" config core.hooksPath)" = "$C/.githooks" ]; then
  ok "clean HOME from setup through first ctx-save"
else
  bad "clean HOME rc=$rc/$rc1/$rc2 files=[$files] $out $out2"
fi

# Standalone mode without .context still excludes 00_playground via info/exclude
C_FB=$S/c_fallback; mkcode "$C_FB"
git init -q -b main "$C_FB" && git -C "$C_FB" commit -q --allow-empty -m seed
git -C "$H/proj" worktree add -q -b fb "$S/wts/fb" main
W_FB=$S/wts/fb
D_FB=$C_FB/workspaces/proj/fb
out_fb1=$(cd "$W_FB" && HOME=$H "$C_FB/bin/ctx-init" 2>&1); rc_fb1=$?
echo tmp > "$D_FB/00_playground/tmp.txt"; echo keep > "$D_FB/00_playground/shared/keep.txt"
out_fb2=$(cd "$W_FB" && HOME=$H "$C_FB/bin/ctx-save" "fallback save" 2>&1); rc_fb2=$?
out_fb3=$(HOME=$H "$C_FB/bin/ctx-setup" 2>&1)
files_fb=$(git -C "$C_FB" show --name-only --format= HEAD)
if [ $rc_fb1 -eq 0 ] && [ $rc_fb2 -eq 0 ] \
   && grep -qx 'workspaces/proj/fb/00_playground/shared/keep.txt' <<<"$files_fb" \
   && ! grep -q tmp.txt <<<"$files_fb" \
   && grep -qxF '**/00_playground/*' "$C_FB/.git/info/exclude" \
   && grep -qxF '!**/00_playground/shared/' "$C_FB/.git/info/exclude" \
   && grep -qx 'OK   core.hooksPath = .githooks' <<<"$out_fb3"; then
  ok "standalone code repo excludes playground via info/exclude"
else
  bad "standalone playground exclude rc=$rc_fb1/$rc_fb2 files=[$files_fb] $out_fb1 $out_fb2 $out_fb3"
fi

out=$(cd "$W" && HOME=$H "$X/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'KR7 via symlink' <<<"$out"; then
  ok "ctx-status reads strategy via .strategy symlink"; else bad "ctx-status strategy rc=$rc $out"; fi

# External extension contract for bin/_ctx-lib.sh (ctx_resolve_ctx, CTX_DIR, CTX_DATA, empty stdout)
lib_resolve() {
  bash -c 'source "$1" && ctx_resolve_ctx "$2" && printf "%s\n%s\n" "$CTX_DIR" "$CTX_DATA"' _ "$1" "$2"
}
mkdir -p "$S/decoy"
ln -sfn "$S/decoy" "$W/.agent-context"
out=$(cd "$W" && HOME=$H lib_resolve "$X/_ctx-lib.sh" "" 2>"$S/err"); rc=$?
ln -sfn "$D" "$W/.agent-context"
if [ $rc -eq 0 ] && [ "$out" = "$D"$'\n'"$S/data" ] && [ ! -s "$S/err" ]; then
  ok "ctx_resolve_ctx contract sets CTX_DIR and CTX_DATA with empty stdout in worktree"
else
  bad "lib contract worktree rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

out=$(cd "$W" && HOME=$H lib_resolve "$X/_ctx-lib.sh" main 2>"$S/err"); rc=$?
if [ $rc -ne 0 ] && [ -z "$out" ] && grep -q 'worktrees do not use topics' "$S/err"; then
  ok "ctx_resolve_ctx contract rejects topic in worktree on stderr with empty stdout"
else
  bad "lib contract worktree topic rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

out=$(cd "$W" && HOME=$H Z_AGENT_CONTEXT=$S/data lib_resolve "$X/_ctx-lib.sh" "" 2>"$S/err"); rc=$?
if [ $rc -eq 0 ] && [ "$out" = "$D"$'\n'"$S/data" ] && grep -q 'Z_AGENT_CONTEXT' "$S/err"; then
  ok "ctx_resolve_ctx contract keeps override notices on stderr"
else
  bad "lib contract override rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

E=$H/ext-dir; mkdir -p "$E"
(cd "$E" && HOME=$H "$X/ctx-init" --on --topic alpha >/dev/null 2>&1) || bad "ext-dir alpha init failed"
ED=$S/data/workspaces/ext-dir
out=$(cd "$E" && HOME=$H lib_resolve "$X/_ctx-lib.sh" "" 2>"$S/err"); rc=$?
if [ $rc -eq 0 ] && [ "$out" = "$ED/alpha"$'\n'"$S/data" ] && [ ! -s "$S/err" ]; then
  ok "ctx_resolve_ctx contract resolves sole dir-mode topic with empty stdout"
else
  bad "lib contract dir sole rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

(cd "$E" && HOME=$H "$X/ctx-init" --on --topic beta >/dev/null 2>&1) || bad "ext-dir beta init failed"
(cd "$E" && HOME=$H "$X/ctx-session" --topic beta sid-beta >/dev/null 2>&1) || bad "ext-dir beta session failed"
out=$(cd "$E" && HOME=$H ANTIGRAVITY_CONVERSATION_ID=sid-beta lib_resolve "$X/_ctx-lib.sh" "" 2>"$S/err"); rc=$?
out2=$(cd "$E" && HOME=$H lib_resolve "$X/_ctx-lib.sh" alpha 2>"$S/err2"); rc2=$?
if [ $rc -eq 0 ] && [ "$out" = "$ED/beta"$'\n'"$S/data" ] && [ ! -s "$S/err" ] \
   && [ $rc2 -eq 0 ] && [ "$out2" = "$ED/alpha"$'\n'"$S/data" ] && [ ! -s "$S/err2" ]; then
  ok "ctx_resolve_ctx contract resolves dir-mode topics by session ID and explicit topic"
else
  bad "lib contract dir multi rc=$rc/$rc2 out=[$out] err=[$(cat "$S/err")] out2=[$out2] err2=[$(cat "$S/err2")]"
fi

out=$(cd "$E" && HOME=$H lib_resolve "$X/_ctx-lib.sh" "" 2>"$S/err"); rc=$?
if [ $rc -ne 0 ] && [ -z "$out" ] && grep -q 'cannot determine topic' "$S/err"; then
  ok "ctx_resolve_ctx contract fails on stderr with empty stdout when topic is ambiguous"
else
  bad "lib contract dir ambiguous rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

P=$H/plain-dir; mkdir -p "$P"
out=$(cd "$P" && HOME=$H lib_resolve "$X/_ctx-lib.sh" "" 2>"$S/err"); rc=$?
if [ $rc -ne 0 ] && [ -z "$out" ] && grep -q 'not a linked worktree' "$S/err"; then
  ok "ctx_resolve_ctx contract fails on stderr with empty stdout outside context"
else
  bad "lib contract plain rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

# One-command setup (--context, --strategy, --install, --test) is all OK on rerun.
H3=$S/home3; mkdir -p "$H3/.gemini/antigravity" "$H3/.claude" "$H3/.codex"
C7=$S/c7; mkcode "$C7"
fake_run() {
  mkdir -p "$1/tests"
  printf '#!/bin/sh\necho "Total pass=1 fail=%s (failed files %s)"\nexit %s\n' "$2" "$2" "$2" > "$1/tests/run"
  chmod +x "$1/tests/run"
}
fake_run "$C7" 0
setup3() { HOME=$H3 "$@" 2>&1; }
noisy() { grep -E '^(FIX|WARN|FAIL)' <<<"$1"; }
out=$(setup3 "$C7/bin/ctx-setup" --context "$S/data3" --strategy "$S/strat" --install --with strategy --test); rc=$?
out2=$(setup3 "$C7/bin/ctx-setup" --context "$S/data3" --strategy "$S/strat" --install --with strategy --test); rc2=$?
if [ $rc -eq 0 ] && grep -q '^FIX' <<<"$out" && [ -d "$S/data3/.git" ] \
   && [ "$(readlink "$H3/.config/z-agent/.code")" = "$C7" ] && [ -L "$H3/.claude/rules/agent_strategy.md" ] \
   && grep -q 'ctx-hook claude' "$H3/.claude/settings.json" && grep -q '^OK   tests/run Total pass=1 fail=0' <<<"$out" \
   && [ $rc2 -eq 0 ] && [ -z "$(noisy "$out2")" ] && grep -q '^OK   rules, skills, and hooks installed' <<<"$out2"; then
  ok "one-command setup installs and tests cleanly, all OK on rerun"; else bad "one-command rc=$rc/$rc2 $out ---- $out2"; fi

out=$(HOME=$H3 Z_AGENT_CONTEXT=$S/data3 Z_AGENT_STRATEGY=$S/strat AGENT_CONTEXT_ROOT=$S/x CTX_STRATEGY=$S/y \
  "$C7/bin/ctx-setup" 2>&1); rc=$?
good=1
for v in Z_AGENT_CONTEXT Z_AGENT_STRATEGY AGENT_CONTEXT_ROOT CTX_STRATEGY; do
  grep -q "^WARN env $v" <<<"$out" || good=0
done
if [ $rc -eq 0 ] && [ $good -eq 1 ]; then
  ok "ctx-setup flags stray env overrides and retired variables"; else bad "env check rc=$rc $out"; fi

mv "$C7" "$S/c7m"; C7=$S/c7m
out=$(setup3 "$C7/bin/ctx-setup"); rc=$?
out2=$(setup3 "$C7/bin/ctx-setup" --install); rc2=$?
out3=$(setup3 "$C7/bin/ctx-setup"); rc3=$?
if [ $rc -ne 0 ] && grep -q '^FAIL .*/\.code points to a missing path' <<<"$out" && [ $rc2 -eq 0 ] \
   && [ "$(readlink "$H3/.config/z-agent/.code")" = "$C7" ] \
   && [ "$(git -C "$S/data3" config core.hooksPath)" = "$C7/.githooks" ] \
   && [ $rc3 -eq 0 ] && [ -z "$(noisy "$out3")" ]; then
  ok "ctx-setup detects moved clone and --install repairs it"; else bad "moved clone rc=$rc/$rc2/$rc3 $out ---- $out2 ---- $out3"; fi

out=$(setup3 "$C7/bin/ctx-setup" --install --without strategy); rc=$?
out2=$(setup3 "$C7/bin/ctx-setup" --install --with strategy); rc2=$?
if [ $rc -eq 0 ] && [ "$(grep -c '^WARN .*strategy module is off' <<<"$out")" -eq 3 ] \
   && [ $rc2 -eq 0 ] && ! grep -q 'strategy module is off' <<<"$out2"; then
  ok "warns when strategy layer is configured but strategy module is off"; else bad "strategy module rc=$rc/$rc2 $out"; fi

fake_run "$C7" 1
out=$(setup3 "$C7/bin/ctx-setup" --test); rc=$?
fake_run "$C7" 0
if [ $rc -ne 0 ] && grep -q '^FAIL tests/run' <<<"$out" && grep -q 'fail=1' <<<"$out"; then
  ok "--test failure reports FAIL"; else bad "--test fail rc=$rc $out"; fi

C8=$S/c8; mkcode "$C8"; ln -s "$S/data3" "$C8/.context"
out=$(setup3 "$C8/bin/ctx-setup"); rc=$?
out2=$(setup3 "$C8/bin/ctx-setup" --install); rc2=$?
if grep -q '^WARN sessions use another clone' <<<"$out" && ! grep -q '^FAIL' <<<"$out" && [ $rc2 -ne 0 ] && grep -q '^FAIL' <<<"$out2" \
   && [ "$(readlink "$H3/.config/z-agent/.code")" = "$C7" ]; then
  ok "warns on another clone and refuses to overwrite .code on --install"; else bad "other clone rc=$rc/$rc2 $out ---- $out2"; fi

out=$(setup3 "$C8/bin/ctx-setup" --with strategy); rc=$?
if [ $rc -ne 0 ] && grep -q -- '--install' <<<"$out"; then
  ok "--with requires --install"; else bad "--with alone rc=$rc $out"; fi

H4=$S/home4; mkdir -p "$H4/.codex" "$H4/dot"
printf '# dotfiles\n' > "$H4/dot/AGENTS.md"; ln -s ../dot/AGENTS.md "$H4/.codex/AGENTS.md"
C9=$S/c9; mkcode "$C9"; ln -s "$S/data3" "$C9/.context"
out=$(HOME=$H4 "$C9/bin/ctx-setup" --install 2>&1); rc=$?
out2=$(HOME=$H4 "$C9/bin/ctx-setup" 2>&1); rc2=$?
good=1
for o in "$out" "$out2"; do
  grep -q '^WARN Codex rules NOT loaded, so Codex sessions run without the HANDOFF rules (agent_context.md) and the publishing-approval rule (publishing_approval.md)' <<<"$o" || good=0
  ! grep -qE '^OK   rules, skills, and hooks installed|not installed or incomplete|^FAIL' <<<"$o" || good=0
done
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ $good -eq 1 ] && [ "$(cat "$H4/dot/AGENTS.md")" = "# dotfiles" ]; then
  ok "ctx-setup reports Codex rules that cannot load as WARN with the consequence"; else bad "codex not loaded rc=$rc/$rc2 $out ---- $out2"; fi

H5=$S/home5; mkdir -p "$H5"
HOME=$H5 "$C9/bin/ctx-install" >/dev/null 2>&1
out=$(HOME=$H5 "$C9/bin/ctx-setup" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^WARN no tools detected' <<<"$out" \
   && grep -q '^WARN rules, skills, and hooks are not installed or incomplete' <<<"$out" \
   && ! grep -q '^OK   rules, skills, and hooks installed' <<<"$out"; then
  ok "ctx-setup warns instead of OK when no tools are detected"
else
  bad "no tools setup rc=$rc $out"
fi

# rev-parse path options must pass --path-format=absolute
relpath_calls() {
  grep -nE 'rev-parse.*[^A-Za-z0-9_-]--(git-dir|git-common-dir|git-path)([^A-Za-z0-9_-]|$)' "$@" \
    | grep -vE '^([^:]+:)?[0-9]+:[[:space:]]*#' | grep -v -- '--path-format=absolute'
}
printf '%s\n' 'a="$(git rev-parse --git-dir)"' 'b="$(git rev-parse --path-format=absolute --git-path x)"' \
  '  # git rev-parse --git-common-dir example' 'c="$(git rev-parse --absolute-git-dir)"' > "$S/lint.sh"
out=$(relpath_calls "$S/lint.sh")
if [ "$out" = '1:a="$(git rev-parse --git-dir)"' ]; then
  ok "rev-parse path lint catches only missing --path-format=absolute"; else bad "rev-parse lint sample [$out]"; fi
out=$(relpath_calls "$SRC"/bin/*)
if [ -z "$out" ]; then
  ok "all bin rev-parse path calls use --path-format=absolute"; else bad "relative rev-parse found: $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
