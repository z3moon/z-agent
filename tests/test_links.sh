#!/usr/bin/env bash
# Test unified local bindings (links.json), the worktree .z-context shortcut, read-only directories,
# ctx-init --prune, ctx-setup --migrate-links, and malformed registry safety.
#
# Usage  tests/test_links.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
SRC="$(cd "$BIN/.." && pwd -P)"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
cleanup() {
  chmod -R u+w "$S" 2>/dev/null || true
  rm -rf "$S"
}
trap cleanup EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY Z_AGENT_CONFIG
export HOME=$S/home XDG_CONFIG_HOME=$S/home/.config GIT_CONFIG_NOSYSTEM=1
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

W=$Z_AGENT_CONTEXT/workspaces
REG=$HOME/.local/state/z-agent/links.json
mkdir -p "$HOME"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
mkcode() {
  mkdir -p "$1"
  cp -R "$SRC/bin" "$SRC/rules" "$SRC/skills" "$SRC/.githooks" "$SRC"/_template_* "$1/"
  ln -s "$Z_AGENT_CONTEXT" "$1/.context"
  ln -s "$S/no-strategy" "$1/.strategy"
}
C=$S/code; mkcode "$C"
std() { printf '{"session_id": "%s", "cwd": "%s", "hook_event_name": "SessionStart"}' "$1" "$2"; }

# 1. Worktrees get only a .z-context shortcut listed in info/exclude, and read-only dir mode writes nothing in the tree
R=$HOME/repo
git init -q -b main "$R" && git -C "$R" commit -q --allow-empty -m init
rm -f "$R/.git/info/exclude"
WT=$HOME/wt-clean
git -C "$R" worktree add -q -b wt-clean "$WT" main
N=$HOME/ro-notes
mkdir -p "$N"
chmod 555 "$N"
out_wt=$(cd "$WT" && "$BIN/ctx-start" --session sw1 2>&1); rc_wt=$?
out_ro=$(cd "$N" && "$BIN/ctx-init" --on --topic t1 2>&1); rc_ro=$?
out_ros=$(cd "$N" && "$BIN/ctx-start" --session sr1 --topic t1 2>&1); rc_ros=$?
if [ $rc_wt -eq 0 ] && [ $rc_ro -eq 0 ] && [ $rc_ros -eq 0 ] \
   && [ ! -e "$WT/.agent-context" ] && [ ! -L "$WT/.agent-context" ] \
   && [ "$(readlink "$WT/.z-context")" = "$W/repo/wt-clean" ] \
   && [ "$(cat "$R/.git/info/exclude")" = /.z-context ] && [ -z "$(git -C "$WT" status --porcelain)" ] \
   && [ -z "$(ls -A "$N")" ] && [ -f "$REG" ] \
   && grep -qF "1. $W/repo/wt-clean/HANDOFF.md" <<<"$out_wt" \
   && grep -qF "1. $W/ro-notes/t1/HANDOFF.md" <<<"$out_ros"; then
  ok "worktree gets an excluded .z-context shortcut and read-only dir mode writes nothing in the tree"
else
  bad "zero-write rc=$rc_wt/$rc_ro/$rc_ros wt=[$out_wt] ro=[$out_ro] ros=[$out_ros]"
fi

# 2. Stale binding detection in ctx-setup and cleanup via ctx-init --prune (both worktree and dir mode)
STALE_D=$HOME/stale-dir
mkdir -p "$STALE_D"
(cd "$STALE_D" && "$BIN/ctx-init" --on >/dev/null 2>&1)
STALE_WT=$HOME/wt-stale
git -C "$R" worktree add -q -b wt-stale "$STALE_WT" main
(cd "$STALE_WT" && "$BIN/ctx-init" >/dev/null 2>&1)
rm -rf "$STALE_D" "$STALE_WT"
git -C "$R" worktree prune
out_su=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" 2>&1)
out_pr1=$("$BIN/ctx-init" --prune 2>&1); rc_pr1=$?
out_pr2=$("$BIN/ctx-init" --prune 2>&1); rc_pr2=$?
out_su2=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" 2>&1)
if grep -q 'WARN links: stale dir binding .*stale-dir.*ctx-init --prune' <<<"$out_su" \
   && grep -q 'WARN links: stale worktree binding .*wt-stale.*ctx-init --prune' <<<"$out_su" \
   && [ $rc_pr1 -eq 0 ] && grep -q 'ctx-init: pruned .*stale-dir (dir)' <<<"$out_pr1" \
   && grep -q 'ctx-init: pruned .*wt-stale (worktree)' <<<"$out_pr1" \
   && [ $rc_pr2 -eq 0 ] && grep -qxF 'ctx-init: no stale bindings' <<<"$out_pr2" \
   && ! grep -q 'WARN links: stale' <<<"$out_su2" \
   && grep -q 'OK   links: 2 local context bindings' <<<"$out_su2" \
   && (cd "$WT" && "$BIN/ctx-status" >/dev/null 2>&1) \
   && (cd "$N" && "$BIN/ctx-status" --topic t1 >/dev/null 2>&1); then
  ok "ctx-setup warns on stale worktree/dir bindings and ctx-init --prune removes only stale entries"
else
  bad "stale/prune rc=$rc_pr1/$rc_pr2 su=[$out_su] pr1=[$out_pr1] pr2=[$out_pr2] su2=[$out_su2]"
fi

# 3. Legacy .agent-context detection and migration via ctx-setup --migrate-links (dir + worktree)
LEG_D=$HOME/legacy-notes
mkdir -p "$LEG_D"
(cd "$LEG_D" && "$BIN/ctx-init" --on --topic leg >/dev/null 2>&1)
(cd "$LEG_D" && "$BIN/ctx-init" --off >/dev/null 2>&1)
ln -s "$W/legacy-notes" "$LEG_D/.agent-context"

LEG_WT=$HOME/wt-legacy
git -C "$R" worktree add -q -b wt-legacy "$LEG_WT" main
(cd "$LEG_WT" && "$BIN/ctx-init" >/dev/null 2>&1)
python3 "$BIN/_ctx_links.py" remove "$LEG_WT" worktree >/dev/null
ln -s "$W/repo/wt-legacy" "$LEG_WT/.agent-context"

out_warn=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" 2>&1)
out_mig1=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" --migrate-links 2>&1); rc_m1=$?
out_mig2=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" --migrate-links 2>&1); rc_m2=$?
if grep -q 'WARN links: legacy .agent-context symlink at ~/legacy-notes (dir' <<<"$out_warn" \
   && grep -q 'WARN links: legacy .agent-context symlink at ~/wt-legacy (worktree' <<<"$out_warn" \
   && [ $rc_m1 -eq 0 ] && [ $rc_m2 -eq 0 ] \
   && grep -q 'FIX  links: migrated dir .*legacy-notes' <<<"$out_mig1" \
   && grep -q 'FIX  links: migrated worktree .*wt-legacy' <<<"$out_mig1" \
   && grep -q 'OK   links: no legacy .agent-context symlinks to migrate' <<<"$out_mig2" \
   && [ ! -L "$LEG_D/.agent-context" ] && [ ! -L "$LEG_WT/.agent-context" ] \
   && (cd "$LEG_D" && "$BIN/ctx-status" --topic leg >/dev/null 2>&1) \
   && (cd "$LEG_WT" && "$BIN/ctx-status" >/dev/null 2>&1); then
  ok "ctx-setup detects legacy .agent-context symlinks and --migrate-links moves them into links.json"
else
  bad "migrate rc=$rc_m1/$rc_m2 warn=[$out_warn] mig1=[$out_mig1] mig2=[$out_mig2]"
fi

# 4. Flag guards and malformed/symlinked links.json safety
good=1
"$BIN/ctx-init" --prune --on >/dev/null 2>&1 && good=0
"$BIN/ctx-init" --prune --off >/dev/null 2>&1 && good=0
"$BIN/ctx-init" --prune --main-branch main >/dev/null 2>&1 && good=0
"$BIN/ctx-init" --prune --existing continue >/dev/null 2>&1 && good=0
BAD_HOME=$S/badhome; mkdir -p "$BAD_HOME/.local/state/z-agent" "$BAD_HOME/d"
printf '{broken' > "$BAD_HOME/.local/state/z-agent/links.json"
out_bhk=$(printf '%s' "$(std b1 "$BAD_HOME/d")" | HOME="$BAD_HOME" "$C/bin/ctx-hook" claude 2>&1); rc_bhk=$?
out_bwr=$(cd "$BAD_HOME/d" && HOME="$BAD_HOME" "$BIN/ctx-init" --on 2>&1); rc_bwr=$?
out_bsu=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; HOME="$BAD_HOME" "$C/bin/ctx-setup" 2>&1)
SYM_HOME=$S/symhome; mkdir -p "$SYM_HOME/.local/state/z-agent" "$SYM_HOME/d"
printf '{"version": 1, "links": {}}\n' > "$S/sym-target.json"
ln -s "$S/sym-target.json" "$SYM_HOME/.local/state/z-agent/links.json"
out_swr=$(cd "$SYM_HOME/d" && HOME="$SYM_HOME" "$BIN/ctx-init" --on 2>&1); rc_swr=$?
out_ssu=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; HOME="$SYM_HOME" "$C/bin/ctx-setup" 2>&1)
if [ $good -eq 1 ] && [ $rc_bhk -eq 0 ] && [ $rc_bwr -ne 0 ] && [ $rc_swr -ne 0 ] \
   && grep -q 'WARN links:' <<<"$out_bsu" && grep -q 'WARN links:' <<<"$out_ssu" \
   && [ -L "$SYM_HOME/.local/state/z-agent/links.json" ]; then
  ok "flag guards and malformed/symlinked links.json safety behave properly"
else
  bad "guards good=$good rcs=$rc_bhk/$rc_bwr/$rc_swr bwr=[$out_bwr] swr=[$out_swr] bsu=[$out_bsu] ssu=[$out_ssu]"
fi

# 5. Moving a bound worktree preserves identity via git_id for status, archive, and lazy rekey on ctx-start
MV_WT=$HOME/wt-move-src
MV_DST=$HOME/wt-move-dst
git -C "$R" worktree add -q -b wt-move "$MV_WT" main
(cd "$MV_WT" && "$BIN/ctx-start" --session sm1 >/dev/null 2>&1)
git -C "$R" worktree move "$MV_WT" "$MV_DST"
git -C "$MV_DST" checkout -q --detach
git -C "$R" branch -D wt-move >/dev/null
out_mv=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc_mv=$?
out_mva=$(cd /tmp && "$BIN/ctx-archive" -w repo wt-move-src --abandoned 2>&1); rc_mva=$?
rem_mv=$(python3 "$BIN/_ctx_links.py" get "$MV_DST" worktree)
rem_old=$(python3 "$BIN/_ctx_links.py" get "$MV_WT" worktree)
RK_SRC=$HOME/rk1/wt-rekey
RK_DST=$HOME/rk2/wt-rekey
mkdir -p "$HOME/rk1" "$HOME/rk2"
git -C "$R" worktree add -q -b wt-rekey "$RK_SRC" main
(cd "$RK_SRC" && "$BIN/ctx-start" --session rk1 >/dev/null 2>&1)
git -C "$R" worktree move "$RK_SRC" "$RK_DST"
(cd "$RK_DST" && "$BIN/ctx-start" --session rk2 >/dev/null 2>&1)
out_rkpr=$("$BIN/ctx-init" --prune 2>&1); rc_rkpr=$?
out_rksu=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" 2>&1)
rk_after=$(python3 "$BIN/_ctx_links.py" get "$RK_DST" worktree)
if [ $rc_mv -eq 0 ] && ! grep -qF 'wt-move-src (' <<<"$out_mv" \
   && [ $rc_mva -eq 0 ] && grep -qF "ctx-archive: removed binding $MV_DST" <<<"$out_mva" \
   && grep -qF "ctx-archive: detached worktree $MV_DST" <<<"$out_mva" \
   && [ -z "$rem_mv" ] && [ -z "$rem_old" ] \
   && [ $rc_rkpr -eq 0 ] && grep -qxF 'ctx-init: no stale bindings' <<<"$out_rkpr" \
   && ! grep -q 'WARN links: stale' <<<"$out_rksu" && [ "$rk_after" = "$W/repo/wt-rekey" ]; then
  ok "moving a bound worktree preserves identity, archives cleanly, and rekeys on ctx-start"
else
  bad "move rc=$rc_mv/$rc_mva/$rc_rkpr rem=[$rem_mv/$rem_old] rk=[$rk_after] rkpr=[$out_rkpr] rksu=[$out_rksu]"
fi

# 6. Detached worktree dir and malformed target prune cleanly; ctx-archive stops before mutating on symlinked links.json; migrate skips conflicting live binding
DET_WT=$HOME/wt-det
git -C "$R" worktree add -q -b wt-det "$DET_WT" main
(cd "$DET_WT" && "$BIN/ctx-init" >/dev/null 2>&1)
rm -f "$DET_WT/.git"
git -C "$R" worktree prune
python3 - "$REG" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["links"]["/tmp/nonexistent-bad-target"] = {"mode": "dir", "workspace": "x", "target": ["bad"]}
json.dump(d, open(sys.argv[1], "w"))
PY
out_dsu=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" 2>&1)
out_dpr=$("$BIN/ctx-init" --prune 2>&1); rc_dpr=$?

# Conflicting legacy symlink must not overwrite live binding
CONF_WT=$HOME/wt-conf
git -C "$R" worktree add -q -b wt-conf "$CONF_WT" main
(cd "$CONF_WT" && "$BIN/ctx-init" >/dev/null 2>&1)
ln -s "$W/repo/wt-clean" "$CONF_WT/.agent-context"
out_cmig=$(unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY; "$C/bin/ctx-setup" --migrate-links 2>&1); rc_cmig=$?
conf_cur=$(python3 "$BIN/_ctx_links.py" get "$CONF_WT" worktree)
rm -f "$CONF_WT/.agent-context"

# Symlinked links.json stops ctx-archive before mutating HANDOFF.md
ARCH_WT=$HOME/wt-symarch
git -C "$R" worktree add -q -b wt-symarch "$ARCH_WT" main
(cd "$ARCH_WT" && "$BIN/ctx-init" >/dev/null 2>&1)
cp "$W/repo/wt-symarch/HANDOFF.md" "$S/symarch.before"
mv "$REG" "$S/real-links.json"
ln -s "$S/real-links.json" "$REG"
out_sa=$(cd "$ARCH_WT" && "$BIN/ctx-archive" wt-symarch --abandoned 2>&1); rc_sa=$?
rm -f "$REG"; mv "$S/real-links.json" "$REG"
if grep -q 'WARN links: stale worktree binding .*wt-det.*not a git worktree' <<<"$out_dsu" \
   && [ $rc_dpr -eq 0 ] && grep -q 'ctx-init: pruned .*wt-det (worktree)' <<<"$out_dpr" \
   && grep -q 'ctx-init: pruned /tmp/nonexistent-bad-target (dir) -> ? (' <<<"$out_dpr" \
   && [ $rc_cmig -eq 0 ] && grep -q 'WARN links: skipped legacy .agent-context at .*wt-conf' <<<"$out_cmig" \
   && [ "$conf_cur" = "$W/repo/wt-conf" ] \
   && [ $rc_sa -ne 0 ] && cmp -s "$W/repo/wt-symarch/HANDOFF.md" "$S/symarch.before" \
   && ! grep -q 'could not be fully undone' <<<"$out_sa"; then
  ok "detached worktrees and malformed targets prune cleanly, conflicting migrations skip, and symlinked links.json blocks ctx-archive before edits"
else
  bad "edge6 rc=$rc_dpr/$rc_cmig/$rc_sa conf=[$conf_cur] dsu=[$out_dsu] dpr=[$out_dpr] cmig=[$out_cmig] sa=[$out_sa]"
fi

# 7. ctx-init --prune --dry-run inspects stale worktrees and dir topics, and selective --prune removes only chosen paths
DRY_D=$HOME/dry-notes
mkdir -p "$DRY_D"
(cd "$DRY_D" && "$BIN/ctx-init" --on --topic alpha >/dev/null 2>&1)
(cd "$DRY_D" && "$BIN/ctx-init" --on --topic beta >/dev/null 2>&1)
# Add a non-topic worktree context in the same workspace to ensure stale-report filters strictly by topic frontmatter
mkdir -p "$W/dry-notes/wt-mixed"
printf -- '---\nworkspace: dry-notes\nbranch_dir: wt-mixed\nbranch: feat/mixed\nstatus: active\nupdated: 2026-01-01\n---\n' > "$W/dry-notes/wt-mixed/HANDOFF.md"
DRY_WT=$HOME/wt-dry
git -C "$R" worktree add -q -b wt-dry "$DRY_WT" main
(cd "$DRY_WT" && "$BIN/ctx-init" >/dev/null 2>&1)
python3 - "$W/repo/wt-dry/HANDOFF.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read().replace("worktrees:\n", "worktrees:\n  - other-box.example: ~/wt/wt-dry\n", 1)
open(p, "w").write(s)
PY
rm -rf "$DRY_D" "$DRY_WT"
git -C "$R" worktree prune
cp "$REG" "$S/reg.before-dry"
out_dry=$("$BIN/ctx-init" --prune --dry-run 2>&1); rc_dry=$?
dry_same=0; cmp -s "$REG" "$S/reg.before-dry" && dry_same=1
# Flag guards for --dry-run and positional args outside --prune
fg_ok=1
"$BIN/ctx-init" --dry-run >/dev/null 2>&1 && fg_ok=0
"$BIN/ctx-init" --prune --dry-run "$DRY_D" >/dev/null 2>&1 && fg_ok=0
"$BIN/ctx-init" --on "$DRY_D" >/dev/null 2>&1 && fg_ok=0
# Selective prune removes only DRY_D, leaving DRY_WT and live WT untouched
out_sel1=$("$BIN/ctx-init" --prune "$DRY_D" "$WT" 2>&1); rc_sel1=$?
out_dry2=$("$BIN/ctx-init" --prune --dry-run 2>&1); rc_dry2=$?
out_sel2=$("$BIN/ctx-init" --prune "$DRY_WT" 2>&1); rc_sel2=$?
out_dry3=$("$BIN/ctx-init" --prune --dry-run 2>&1); rc_dry3=$?
if [ $rc_dry -eq 0 ] && [ $dry_same -eq 1 ] && [ $fg_ok -eq 1 ] \
   && grep -qF '[dir] ~/dry-notes ->' <<<"$out_dry" \
   && grep -q '  topic   : alpha (status active,' <<<"$out_dry" \
   && grep -q '  topic   : beta (status active,' <<<"$out_dry" \
   && ! grep -qF 'wt-mixed' <<<"$out_dry" \
   && grep -qF '  archive : ctx-archive -w dry-notes <topic> --abandoned|--merged' <<<"$out_dry" \
   && grep -qF '[worktree] ~/wt-dry ->' <<<"$out_dry" \
   && grep -q '  context : repo/wt-dry (status active, branch wt-dry (exists),.*other hosts: other-box.example)' <<<"$out_dry" \
   && grep -qF '  archive : ctx-archive -w repo wt-dry --abandoned|--merged' <<<"$out_dry" \
   && [ $rc_sel1 -eq 0 ] && grep -q 'ctx-init: pruned .*dry-notes (dir)' <<<"$out_sel1" \
   && ! grep -q 'wt-dry' <<<"$out_sel1" && ! grep -q 'wt-clean' <<<"$out_sel1" \
   && [ $rc_dry2 -eq 0 ] && ! grep -q 'dry-notes' <<<"$out_dry2" && grep -q 'wt-dry' <<<"$out_dry2" \
   && [ $rc_sel2 -eq 0 ] && grep -q 'ctx-init: pruned .*wt-dry (worktree)' <<<"$out_sel2" \
   && [ $rc_dry3 -eq 0 ] && grep -qxF 'ctx-init: no stale bindings' <<<"$out_dry3" \
   && (cd "$WT" && "$BIN/ctx-status" >/dev/null 2>&1); then
  ok "ctx-init --prune --dry-run reports stale contexts and topics accurately and selective --prune removes only chosen stale paths"
else
  bad "dry/sel rcs=$rc_dry/$rc_sel1/$rc_dry2/$rc_sel2/$rc_dry3 fg=$fg_ok dry=[$out_dry] sel1=[$out_sel1] dry2=[$out_dry2] dry3=[$out_dry3]"
fi

# 8. ctx-start repairs the .z-context shortcut (also after a data repo move), leaves user paths alone, skips dir mode,
#    and ctx-archive removes it (restored on undo)
SC=$HOME/wt-sc
git -C "$R" worktree add -q -b wt-sc "$SC" main
(cd "$SC" && "$BIN/ctx-start" --session sc1 >/dev/null 2>&1)
rm "$SC/.z-context"
(cd "$SC" && "$BIN/ctx-start" --session sc2 >/dev/null 2>&1)
sc_re=$(readlink "$SC/.z-context")
ln -sfn "$W/repo/wt-clean" "$SC/.z-context"
(cd "$SC" && "$BIN/ctx-start" --session sc3 >/dev/null 2>&1)
sc_fix=$(readlink "$SC/.z-context")
ln -sfn /gone/ctx/workspaces/repo/wt-sc "$SC/.z-context"
out_mvd=$(cd "$SC" && "$BIN/ctx-start" --session sc4 2>&1)
sc_mvd=$(readlink "$SC/.z-context")
sc_st=$(git -C "$SC" status --porcelain)
sc_ex=$(grep -cxF /.z-context "$R/.git/info/exclude")
UF=$HOME/wt-userfile
git -C "$R" worktree add -q -b wt-userfile "$UF" main
echo mine > "$UF/.z-context"
out_uf=$(cd "$UF" && "$BIN/ctx-start" --session uf1 2>&1); rc_uf=$?
UL=$HOME/wt-userlink
git -C "$R" worktree add -q -b wt-userlink "$UL" main
ln -s "$HOME" "$UL/.z-context"
out_ul=$(cd "$UL" && "$BIN/ctx-start" --session ul1 2>&1)
DM=$HOME/dm-repo
git init -q -b main "$DM" && git -C "$DM" commit -q --allow-empty -m init
rm -f "$DM/.git/info/exclude"
(cd "$DM" && "$BIN/ctx-init" --on --topic t1 >/dev/null 2>&1 && "$BIN/ctx-start" --session dm1 --topic t1 >/dev/null 2>&1)
TR=$HOME/wt-tracked
git -C "$R" worktree add -q -b wt-tracked "$TR" main
echo tracked > "$TR/.z-context"
git -C "$TR" add -f .z-context && git -C "$TR" commit -q -m tracked
rm "$TR/.z-context"
out_tr=$(cd "$TR" && "$BIN/ctx-start" --session tr1 2>&1)
RM=$HOME/wt-remove
git -C "$R" worktree add -q -b wt-remove "$RM" main
(cd "$RM" && "$BIN/ctx-start" --session rm1 >/dev/null 2>&1)
[ -L "$RM/.z-context" ] && git -C "$R" worktree remove "$RM" 2>/dev/null; rc_rm=$?
out_sca=$(cd /tmp && "$BIN/ctx-archive" -w repo wt-sc --abandoned 2>&1); rc_sca=$?
UN=$HOME/wt-undo
git -C "$R" worktree add -q -b wt-undo "$UN" main
(cd "$UN" && "$BIN/ctx-start" --session un1 >/dev/null 2>&1)
mkdir -p "$S/hooks" && printf '#!/bin/sh\nexit 1\n' > "$S/hooks/pre-commit" && chmod +x "$S/hooks/pre-commit"
old_hp=$(git -C "$Z_AGENT_CONTEXT" config core.hooksPath)
git -C "$Z_AGENT_CONTEXT" config core.hooksPath "$S/hooks"
out_un=$(cd /tmp && "$BIN/ctx-archive" -w repo wt-undo --abandoned 2>&1); rc_un=$?
if [ -n "$old_hp" ]; then git -C "$Z_AGENT_CONTEXT" config core.hooksPath "$old_hp"
else git -C "$Z_AGENT_CONTEXT" config --unset core.hooksPath; fi
if [ "$sc_re" = "$W/repo/wt-sc" ] && [ "$sc_fix" = "$W/repo/wt-sc" ] && [ -z "$sc_st" ] && [ "$sc_ex" = 1 ] \
   && [ "$sc_mvd" = "$W/repo/wt-sc" ] && ! grep -qF 'z-context' <<<"$out_mvd" \
   && [ $rc_uf -eq 0 ] && [ "$(cat "$UF/.z-context")" = mine ] && grep -qF 'is not a z-agent shortcut' <<<"$out_uf" \
   && [ "$(readlink "$UL/.z-context")" = "$HOME" ] && grep -qF 'is not a z-agent shortcut' <<<"$out_ul" \
   && [ ! -e "$DM/.z-context" ] && [ ! -L "$DM/.z-context" ] && [ ! -e "$DM/.git/info/exclude" ] \
   && [ ! -e "$TR/.z-context" ] && grep -qF 'is tracked by git' <<<"$out_tr" \
   && [ $rc_rm -eq 0 ] && [ ! -e "$RM" ] \
   && [ $rc_sca -eq 0 ] && [ ! -L "$SC/.z-context" ] && grep -qF "removed shortcut $SC/.z-context" <<<"$out_sca" \
   && [ $rc_un -ne 0 ] && grep -q 'every change was undone' <<<"$out_un" \
   && [ "$(readlink "$UN/.z-context")" = "$W/repo/wt-undo" ]; then
  ok "ctx-start repairs .z-context, keeps user paths, and ctx-archive removes it or restores it on undo"
else
  bad "shortcut re=[$sc_re] fix=[$sc_fix] mvd=[$sc_mvd] st=[$sc_st] ex=$sc_ex rc=$rc_uf/$rc_rm/$rc_sca/$rc_un uf=[$out_uf] ul=[$out_ul] tr=[$out_tr] sca=[$out_sca] un=[$out_un]"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
