#!/usr/bin/env bash
# Test _ctx_core.py path resolution and ctx-resolve contract, ctx-setup (--context, --strategy, --install, --test), and rev-parse absolute paths.
#
# Usage  tests/test_paths.sh
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY Z_AGENT_CONFIG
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
where() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1] + "/bin"); import _ctx_core; p = _ctx_core.load_paths(); print(p.data); print(p.strategy)' "$1"; }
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
if [ "$out" = "$S/d1"$'\n'"$C1/.strategy" ] && [ ! -s "$S/err" ]; then
  ok "ignores pre-rename env vars without stderr noise"; else bad "pre-rename env [$out] $(cat "$S/err")"; fi

C2=$S/c2; mkcode "$C2"; ln -s "$S/gone" "$C2/.context"
out=$(where "$C2" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'broken symlink' <<<"$out"; then
  ok "stops on broken .context symlink"; else bad "broken .context rc=$rc [$out]"; fi
out=$("$C2/bin/ctx-setup" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q '^FAIL .*\.context' <<<"$out" && grep -q '^OK   python3' <<<"$out"; then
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
   && grep -qxF '*.o' "$S/hk-data/.git/info/exclude"; then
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
echo keep > "$D/workfiles/keep.txt"; echo obj > "$D/workfiles/tmp.o"
out2=$(cd "$W" && HOME=$H "$X/ctx-save" "first save" 2>&1); rc2=$?
files=$(git -C "$S/data" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ "$(HOME=$H python3 "$X/_ctx_links.py" get "$W" worktree)" = "$D" ] \
   && [ ! -e "$W/.agent-context" ] && [ ! -L "$W/.agent-context" ] \
   && [ "$(git -C "$S/data" log -1 --format=%s)" = "proj/feat: first save" ] \
   && grep -qx 'workspaces/proj/feat/HANDOFF.md' <<<"$files" \
   && grep -qx 'workspaces/proj/feat/workfiles/keep.txt' <<<"$files" \
   && ! grep -q tmp.o <<<"$files" \
   && [ ! -e "$C/workspaces" ] && [ ! -e "$C/workspaces.json" ] \
   && git -C "$S/data" ls-files --error-unmatch workspaces/proj/workspace.json >/dev/null 2>&1 \
   && [ "$(git -C "$S/data" config core.hooksPath)" = "$C/.githooks" ]; then
  ok "clean HOME from setup through first ctx-save"
else
  bad "clean HOME rc=$rc/$rc1/$rc2 files=[$files] $out $out2"
fi

# Standalone mode without .context still commits workfiles/ and excludes compiled outputs via info/exclude
C_FB=$S/c_fallback; mkcode "$C_FB"
git init -q -b main "$C_FB" && git -C "$C_FB" commit -q --allow-empty -m seed
git -C "$H/proj" worktree add -q -b fb "$S/wts/fb" main
W_FB=$S/wts/fb
D_FB=$C_FB/workspaces/proj/fb
out_fb1=$(cd "$W_FB" && HOME=$H "$C_FB/bin/ctx-init" 2>"$S/fb1.err"); rc_fb1=$?
echo obj > "$D_FB/workfiles/tmp.o"; echo lib > "$D_FB/workfiles/libfoo.so"; echo keep > "$D_FB/workfiles/keep.txt"
out_fb2=$(cd "$W_FB" && HOME=$H "$C_FB/bin/ctx-save" "fallback save" 2>"$S/fb2.err"); rc_fb2=$?
files_fb=$(git -C "$C_FB" show --name-only --format= HEAD)
out_fb3=$(HOME=$H "$C_FB/bin/ctx-setup" 2>&1)
out_fb4=$(cd "$W_FB" && HOME=$H "$C_FB/bin/ctx-start" --session fb-1 2>"$S/fb4.err"); rc_fb4=$?
out_fb5=$(cd "$W_FB" && HOME=$H "$C_FB/bin/ctx-status" 2>"$S/fb5.err"); rc_fb5=$?
if [ $rc_fb1 -eq 0 ] && [ $rc_fb2 -eq 0 ] \
   && grep -qx 'workspaces/proj/fb/workfiles/keep.txt' <<<"$files_fb" \
   && ! grep -q 'tmp\.o' <<<"$files_fb" && ! grep -q 'libfoo\.so' <<<"$files_fb" \
   && grep -qxF '*.o' "$C_FB/.git/info/exclude" \
   && grep -qxF '*.so' "$C_FB/.git/info/exclude" \
   && grep -qx 'OK   core.hooksPath = .githooks' <<<"$out_fb3"; then
  ok "standalone code repo commits workfiles and excludes compiled outputs via info/exclude"
else
  bad "standalone compiled-output exclude rc=$rc_fb1/$rc_fb2 files=[$files_fb] $out_fb1 $out_fb2 $out_fb3"
fi
if [ $rc_fb4 -eq 0 ] && [ $rc_fb5 -eq 0 ] \
   && [ ! -s "$S/fb1.err" ] && [ ! -s "$S/fb2.err" ] && [ ! -s "$S/fb4.err" ] && [ ! -s "$S/fb5.err" ] \
   && ! grep -q 'git remote' <<<"$out_fb1$out_fb2$out_fb3$out_fb4$out_fb5"; then
  ok "standalone code repo without git remote emits no remote warning"
else
  bad "standalone no-remote noise rc=$rc_fb4/$rc_fb5 err=[$(cat "$S/fb1.err" "$S/fb2.err" "$S/fb4.err" "$S/fb5.err")]"
fi

# Standalone mode with a configured git remote emits non-blocking warnings everywhere context is used
C_REM=$S/c_remote; mkcode "$C_REM"
git init -q -b main "$C_REM" && git -C "$C_REM" commit -q --allow-empty -m seed
git -C "$C_REM" remote add origin https://example.com/org/z-agent.git
git -C "$H/proj" worktree add -q -b rem1 "$S/wts/rem1" main
git -C "$H/proj" worktree add -q -b rem2 "$S/wts/rem2" main
W_R1=$S/wts/rem1; W_R2=$S/wts/rem2
out_ri=$(cd "$W_R1" && HOME=$H "$C_REM/bin/ctx-init" 2>"$S/ri.err"); rc_ri=$?
err_ri=$(cat "$S/ri.err")
printf 'note\n' >> "$C_REM/workspaces/proj/rem1/HANDOFF.md"
out_rs=$(cd "$W_R1" && HOME=$H "$C_REM/bin/ctx-save" "remote save" 2>"$S/rs.err"); rc_rs=$?
err_rs=$(cat "$S/rs.err")
if [ $rc_ri -eq 0 ] && [ $rc_rs -eq 0 ] \
   && grep -qF 'git remote origin (https://example.com/org/z-agent.git)' <<<"$err_ri" \
   && grep -qF 'ctx-setup --context' <<<"$err_ri" \
   && ! grep -qF 'git remote' <<<"$out_ri" \
   && grep -qF 'git remote origin (https://example.com/org/z-agent.git)' <<<"$err_rs" \
   && grep -qF 'ctx-setup --context' <<<"$err_rs" \
   && ! grep -qF 'git remote' <<<"$out_rs" \
   && [ "$(git -C "$C_REM" log -1 --format=%s)" = "proj/rem1: remote save" ]; then
  ok "standalone repo with remote warns on stderr in ctx-init and ctx-save without blocking"
else
  bad "standalone remote init/save rc=$rc_ri/$rc_rs out=[$out_ri | $out_rs] err=[$err_ri | $err_rs]"
fi

(cd "$W_R2" && HOME=$H "$C_REM/bin/ctx-start" --session rem-1 >"$S/rstart1.out" 2>"$S/rstart1.err"); rc_r1=$?
(cd "$W_R2" && HOME=$H "$C_REM/bin/ctx-start" --session rem-1 >"$S/rstart2.out" 2>"$S/rstart2.err"); rc_r2=$?
r1_bytes=$(sed -n 's/^--- ctx-start output \([0-9]*\) bytes.*/\1/p' "$S/rstart1.out")
r1_real=$(wc -c <"$S/rstart1.out" | tr -d ' ')
r1_cnt=$(grep -cF 'git remote origin (https://example.com/org/z-agent.git)' "$S/rstart1.out")
r2_cnt=$(grep -cF 'git remote origin (https://example.com/org/z-agent.git)' "$S/rstart2.out")
if [ $rc_r1 -eq 0 ] && [ $rc_r2 -eq 0 ] \
   && [ "$(head -1 "$S/rstart1.out")" = "ctx-start: proj/rem2" ] \
   && [ "$r1_cnt" -eq 1 ] && [ "$r2_cnt" -eq 1 ] \
   && grep -qF 'ctx-setup --context' "$S/rstart1.out" \
   && [ ! -s "$S/rstart1.err" ] && [ ! -s "$S/rstart2.err" ] \
   && [ -n "$r1_bytes" ] && [ "$r1_bytes" = "$r1_real" ]; then
  ok "ctx-start warns once inline with exact byte count and clean stderr on standalone remote"
else
  bad "standalone remote start rc=$rc_r1/$rc_r2 cnt=$r1_cnt/$r2_cnt bytes=$r1_bytes/$r1_real err=[$(cat "$S/rstart1.err" "$S/rstart2.err")] head=[$(head -5 "$S/rstart1.out")]"
fi

out_rst=$(cd "$W_R2" && HOME=$H "$C_REM/bin/ctx-status" 2>"$S/rst.err"); rc_rst=$?
out_rsu=$(HOME=$H "$C_REM/bin/ctx-setup" 2>&1); rc_rsu=$?
out_rskip=$(cd "$H/proj" && HOME=$H "$C_REM/bin/ctx-start" --session rem-skip 2>"$S/rskip.err"); rc_rskip=$?
out_rlib=$(cd "$W_R2" && HOME=$H "$C_REM/bin/ctx-resolve" 2>"$S/rlib.err"); rc_rlib=$?
if [ $rc_rst -eq 0 ] && [ ! -s "$S/rst.err" ] \
   && grep -q '⚠ Context is stored in the code repo.*git remote origin (https://example\.com/org/z-agent\.git)' <<<"$out_rst" \
   && [ $rc_rsu -eq 0 ] \
   && grep -q '^WARN .*\.context is missing.*git remote origin (https://example\.com/org/z-agent\.git)' <<<"$out_rsu" \
   && [ $rc_rskip -eq 0 ] && [ ! -s "$S/rskip.err" ] && ! grep -qF 'git remote' <<<"$out_rskip" \
   && [ $rc_rlib -eq 0 ] && [ ! -s "$S/rlib.err" ] && [ "$out_rlib" = "$C_REM/workspaces/proj/rem2"$'\n'"$C_REM" ]; then
  ok "ctx-status and ctx-setup warn on standalone remote while ctx-start skip and lib contract stay silent"
else
  bad "standalone remote status/setup/skip/lib rc=$rc_rst/$rc_rsu/$rc_rskip/$rc_rlib err=[$(cat "$S/rst.err" "$S/rskip.err" "$S/rlib.err")] setup=[$out_rsu]"
fi

out_rhk=$(printf '{"conversationId":"rem-hk","workspacePaths":["%s"]}' "$W_R2" | HOME=$H "$C_REM/bin/ctx-hook" antigravity 2>"$S/rhk.err"); rc_rhk=$?
msg_rhk=$(python3 -c 'import json,sys; d=json.loads(sys.stdin.read()); print("".join(s["systemMessage"]["systemMessage"] for s in d.get("injectSteps",[])))' <<<"$out_rhk" 2>/dev/null || true)
rhk_cnt=$(grep -cF 'git remote origin (https://example.com/org/z-agent.git)' <<<"$msg_rhk")
if [ $rc_rhk -eq 0 ] && [ "$rhk_cnt" -eq 1 ] && grep -q '^\[z-agent hook\]' <<<"$msg_rhk"; then
  ok "ctx-hook Antigravity JSON stays valid and surfaces standalone remote warning once"
else
  bad "standalone remote hook rc=$rc_rhk cnt=$rhk_cnt out=[$out_rhk] err=[$(cat "$S/rhk.err")]"
fi

R_DIR=$H/rem-dir; mkdir -p "$R_DIR"
out_rd1=$(cd "$R_DIR" && HOME=$H "$C_REM/bin/ctx-init" --on --topic t1 2>"$S/rd1.err"); rc_rd1=$?
out_rd2=$(cd "$R_DIR" && HOME=$H "$C_REM/bin/ctx-init" --on --topic t1 2>"$S/rd2.err"); rc_rd2=$?
git -C "$C_REM" remote add upstream https://example.com/up/z-agent.git
out_rmulti=$(cd "$W_R2" && HOME=$H "$C_REM/bin/ctx-status" 2>&1)
git -C "$C_REM" remote remove origin
out_rup=$(cd "$W_R2" && HOME=$H "$C_REM/bin/ctx-status" 2>&1)
if [ $rc_rd1 -eq 0 ] && [ $rc_rd2 -eq 0 ] \
   && grep -qF 'git remote origin' "$S/rd1.err" && grep -qF 'git remote origin' "$S/rd2.err" \
   && grep -qF 'git remote origin (https://example.com/org/z-agent.git) (+1 more)' <<<"$out_rmulti" \
   && grep -qF 'git remote upstream (https://example.com/up/z-agent.git)' <<<"$out_rup"; then
  ok "dir-mode ctx-init warns on new/existing topic and handles multiple or non-origin remotes"
else
  bad "dir/multi remote rc=$rc_rd1/$rc_rd2 rd1=[$(cat "$S/rd1.err")] rd2=[$(cat "$S/rd2.err")]"
fi

# Separated .context mode stays silent even when both code and context repos have remotes
C_SEP=$S/c_sep; mkcode "$C_SEP"
git init -q -b main "$C_SEP" && git -C "$C_SEP" commit -q --allow-empty -m seed
git -C "$C_SEP" remote add origin https://example.com/org/z-agent.git
git init -q -b main "$S/sep_data" && git -C "$S/sep_data" commit -q --allow-empty -m seed
git -C "$S/sep_data" remote add origin https://example.com/private/ctx.git
ln -s "$S/sep_data" "$C_SEP/.context"
git -C "$H/proj" worktree add -q -b sep1 "$S/wts/sep1" main
W_S1=$S/wts/sep1
out_si=$(cd "$W_S1" && HOME=$H "$C_SEP/bin/ctx-init" 2>"$S/si.err"); rc_si=$?
printf 'note\n' >> "$S/sep_data/workspaces/proj/sep1/HANDOFF.md"
out_ss=$(cd "$W_S1" && HOME=$H "$C_SEP/bin/ctx-save" "sep save" 2>"$S/ss.err"); rc_ss=$?
out_sst=$(cd "$W_S1" && HOME=$H "$C_SEP/bin/ctx-start" --session sep-1 2>"$S/sst.err"); rc_sst=$?
out_ssu=$(HOME=$H "$C_SEP/bin/ctx-setup" 2>&1); rc_ssu=$?
if [ $rc_si -eq 0 ] && [ $rc_ss -eq 0 ] && [ $rc_sst -eq 0 ] && [ $rc_ssu -eq 0 ] \
   && [ ! -s "$S/si.err" ] && [ ! -s "$S/ss.err" ] && [ ! -s "$S/sst.err" ] \
   && ! grep -q 'stored in the code repo' <<<"$out_si$out_ss$out_sst$out_ssu"; then
  ok "separated .context mode emits no standalone remote warning even with remotes on both repos"
else
  bad "separated remote noise rc=$rc_si/$rc_ss/$rc_sst/$rc_ssu err=[$(cat "$S/si.err" "$S/ss.err" "$S/sst.err")]"
fi

out=$(cd "$W" && HOME=$H "$X/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'KR7 via symlink' <<<"$out"; then
  ok "ctx-status reads strategy via .strategy symlink"; else bad "ctx-status strategy rc=$rc $out"; fi

# External extension contract for bin/ctx-resolve (CTX_DIR, CTX_DATA, empty stdout on error)
lib_resolve() {
  if [ -n "$2" ]; then
    "$1" --topic "$2"
  else
    "$1"
  fi
}
mkdir -p "$S/decoy"
ln -sfn "$S/decoy" "$W/.agent-context"
out=$(cd "$W" && HOME=$H lib_resolve "$X/ctx-resolve" "" 2>"$S/err"); rc=$?
rm -f "$W/.agent-context"
if [ $rc -eq 0 ] && [ "$out" = "$D"$'\n'"$S/data" ] && [ ! -s "$S/err" ]; then
  ok "ctx-resolve contract prints CTX_DIR and CTX_DATA with clean stderr in worktree"
else
  bad "lib contract worktree rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

out=$(cd "$W" && HOME=$H lib_resolve "$X/ctx-resolve" main 2>"$S/err"); rc=$?
if [ $rc -ne 0 ] && [ -z "$out" ] && grep -q 'worktrees do not use topics' "$S/err"; then
  ok "ctx-resolve contract rejects topic in worktree on stderr with empty stdout"
else
  bad "lib contract worktree topic rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

out=$(cd "$W" && HOME=$H Z_AGENT_CONTEXT=$S/data lib_resolve "$X/ctx-resolve" "" 2>"$S/err"); rc=$?
if [ $rc -eq 0 ] && [ "$out" = "$D"$'\n'"$S/data" ] && grep -q 'Z_AGENT_CONTEXT' "$S/err"; then
  ok "ctx-resolve contract keeps override notices on stderr"
else
  bad "lib contract override rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

E=$H/ext-dir; mkdir -p "$E"
(cd "$E" && HOME=$H "$X/ctx-init" --on --topic alpha >/dev/null 2>&1) || bad "ext-dir alpha init failed"
ED=$S/data/workspaces/ext-dir
out=$(cd "$E" && HOME=$H lib_resolve "$X/ctx-resolve" "" 2>"$S/err"); rc=$?
if [ $rc -eq 0 ] && [ "$out" = "$ED/alpha"$'\n'"$S/data" ] && [ ! -s "$S/err" ]; then
  ok "ctx-resolve contract resolves sole dir-mode topic with clean stderr"
else
  bad "lib contract dir sole rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

(cd "$E" && HOME=$H "$X/ctx-init" --on --topic beta >/dev/null 2>&1) || bad "ext-dir beta init failed"
(cd "$E" && HOME=$H "$X/ctx-session" --topic beta sid-beta >/dev/null 2>&1) || bad "ext-dir beta session failed"
out=$(cd "$E" && HOME=$H ANTIGRAVITY_CONVERSATION_ID=sid-beta lib_resolve "$X/ctx-resolve" "" 2>"$S/err"); rc=$?
out2=$(cd "$E" && HOME=$H lib_resolve "$X/ctx-resolve" alpha 2>"$S/err2"); rc2=$?
if [ $rc -eq 0 ] && [ "$out" = "$ED/beta"$'\n'"$S/data" ] && [ ! -s "$S/err" ] \
   && [ $rc2 -eq 0 ] && [ "$out2" = "$ED/alpha"$'\n'"$S/data" ] && [ ! -s "$S/err2" ]; then
  ok "ctx-resolve contract resolves dir-mode topics by session ID and explicit topic"
else
  bad "lib contract dir multi rc=$rc/$rc2 out=[$out] err=[$(cat "$S/err")] out2=[$out2] err2=[$(cat "$S/err2")]"
fi

(cd "$E" && HOME=$H "$X/ctx-init" --on --topic 't/nodelete' >/dev/null 2>&1) || bad "ext-dir t/nodelete init failed"
out=$(cd "$E" && HOME=$H lib_resolve "$X/ctx-resolve" 't / nodelete' 2>"$S/err"); rc=$?
out_bad=$(cd "$E" && HOME=$H lib_resolve "$X/ctx-resolve" '///' 2>"$S/err2"); rc_bad=$?
if [ $rc -eq 0 ] && [ "$out" = "$ED/t-nodelete"$'\n'"$S/data" ] && [ ! -s "$S/err" ] \
   && [ $rc_bad -ne 0 ] && [ -z "$out_bad" ] && grep -q '^ctx: ' "$S/err2"; then
  ok "ctx-resolve contract normalizes valid topics and rejects invalid ones on stderr with empty stdout"
else
  bad "lib contract dir norm rc=$rc/$rc_bad out=[$out] err=[$(cat "$S/err")] bad=[$out_bad] err2=[$(cat "$S/err2")]"
fi

out=$(cd "$E" && HOME=$H lib_resolve "$X/ctx-resolve" "" 2>"$S/err"); rc=$?
if [ $rc -ne 0 ] && [ -z "$out" ] && grep -q 'cannot determine topic' "$S/err"; then
  ok "ctx-resolve contract fails on stderr with empty stdout when topic is ambiguous"
else
  bad "lib contract dir ambiguous rc=$rc out=[$out] err=[$(cat "$S/err")]"
fi

P=$H/plain-dir; mkdir -p "$P"
out=$(cd "$P" && HOME=$H lib_resolve "$X/ctx-resolve" "" 2>"$S/err"); rc=$?
if [ $rc -ne 0 ] && [ -z "$out" ] && grep -q 'not a linked worktree' "$S/err"; then
  ok "ctx-resolve contract fails on stderr with empty stdout outside context"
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
for v in Z_AGENT_CONTEXT Z_AGENT_STRATEGY; do
  grep -q "^WARN env $v" <<<"$out" || good=0
done
for v in AGENT_CONTEXT_ROOT AGENT_CONTEXT_DATA AGENT_CONTEXT_STRATEGY CTX_STRATEGY; do
  ! grep -q "env $v" <<<"$out" || good=0
done
if [ $rc -eq 0 ] && [ $good -eq 1 ]; then
  ok "ctx-setup flags stray test env overrides without pre-rename compat warnings"; else bad "env check rc=$rc $out"; fi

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
  grep -q '^WARN Codex: rules NOT loaded\.' <<<"$o" || good=0
  grep -q '^WARN some rules or skills are NOT loaded or incomplete' <<<"$o" || good=0
  ! grep -qE '^OK   rules, skills, and hooks installed|not installed or incomplete|^FAIL' <<<"$o" || good=0
done
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ $good -eq 1 ] && [ "$(cat "$H4/dot/AGENTS.md")" = "# dotfiles" ]; then
  ok "ctx-setup reports Codex rules that cannot load as WARN with the consequence"; else bad "codex not loaded rc=$rc/$rc2 $out ---- $out2"; fi

H4B=$S/home4b; mkdir -p "$H4B/.claude" "$H4B/dot/rules" "$H4B/dot/skills"
ln -s ../dot/rules "$H4B/.claude/rules"
out=$(HOME=$H4B "$C9/bin/ctx-setup" --install 2>&1); rc=$?
out2=$(HOME=$H4B "$C9/bin/ctx-setup" 2>&1); rc2=$?
good=1
for o in "$out" "$out2"; do
  grep -q '^WARN Claude: rules NOT loaded\.' <<<"$o" || good=0
  grep -q '^WARN some rules or skills are NOT loaded or incomplete' <<<"$o" || good=0
  ! grep -qE '^OK   rules, skills, and hooks installed|Codex rules NOT loaded|not installed or incomplete|^FAIL' <<<"$o" || good=0
done
for n in agent_context.md publishing_approval.md; do ln -s "$H4B/.config/z-agent/.code/rules/$n" "$H4B/dot/rules/$n"; done
out3=$(HOME=$H4B "$C9/bin/ctx-setup" 2>&1); rc3=$?
rm -rf "$H4B/.claude/skills" && ln -s ../dot/skills "$H4B/.claude/skills"
out4=$(HOME=$H4B "$C9/bin/ctx-setup" 2>&1); rc4=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ $good -eq 1 ] && [ $rc3 -eq 0 ] \
   && grep -q '^OK   rules, skills, and hooks installed' <<<"$out3" \
   && [ $rc4 -eq 0 ] && grep -q '^WARN Claude: skills NOT loaded\.' <<<"$out4" \
   && grep -q '^WARN some rules or skills are NOT loaded or incomplete' <<<"$out4" \
   && ! grep -q '^OK   rules, skills, and hooks installed' <<<"$out4"; then
  ok "ctx-setup reports unloaded symlinked rule and skill directories as WARN and OK once linked"; else bad "symlink dir setup rc=$rc/$rc2/$rc3/$rc4 [$out] [$out3] [$out4]"; fi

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
