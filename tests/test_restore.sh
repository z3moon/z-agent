#!/usr/bin/env bash
# Test ctx-restore listing, data-only and topic restores, checkout attach (new worktree, existing worktree,
# leftover directory), branch choice, refusals that change nothing, and rollback on a failed commit.
#
# Usage  tests/test_restore.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID HERDR_ENV
export HOME=$S/home GIT_CONFIG_NOSYSTEM=1
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

W=$Z_AGENT_CONTEXT/workspaces/repo
B="$(cd "$BIN" && pwd -P)"
P=$HOME/repo
T=$(date +%F)
mkdir -p "$HOME"
git init -q -b main "$Z_AGENT_CONTEXT" && git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
git init -q -b main "$P" && echo base > "$P/f" && git -C "$P" add f && git -C "$P" commit -q -m init
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
data_head() { git -C "$Z_AGENT_CONTEXT" rev-parse HEAD; }
data_commit() { git -C "$Z_AGENT_CONTEXT" add -A && { git -C "$Z_AGENT_CONTEXT" diff --cached --quiet || git -C "$Z_AGENT_CONTEXT" commit -q -m "$1"; }; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
has_branch() { git -C "$P" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
fm() { sed -n "s/^$2: //p" "$1" | head -1; }
bnd() { python3 "$BIN/_ctx_links.py" get "$1" worktree; }
first() { head -1 <<<"$1"; }
st() {
  local d=$1
  shift
  (cd "$d" && "$BIN/ctx-start" "$@" >"$S/out" 2>"$S/err")
  rc=$?
  out=$(cat "$S/out")
}
rs() {
  (cd "${RS_DIR:-/tmp}" && "$BIN/ctx-restore" "$@" >"$S/out" 2>&1)
  rc=$?
  out=$(grep -v '^ctx: .* overridden by Z_AGENT_' "$S/out" || true)
}
# Snapshot of everything a refused restore must leave alone.
snap() { printf '%s|%s|%s|%s\n' "$(data_head)" "$(data_status)" "$(git -C "$P" worktree list --porcelain)" "$(git -C "$P" for-each-ref)"; }

# Create a context with ctx-start in a new worktree, commit on its branch, and archive it.
mkctx() {
  local name=$1 commit=$2
  git -C "$P" worktree add -q -b "$name" "$S/wt/$name" main
  st "$S/wt/$name" --session "s-$name"
  if [ "$commit" = 1 ]; then
    echo "$name" > "$S/wt/$name/$name.txt"
    git -C "$S/wt/$name" add "$name.txt" && git -C "$S/wt/$name" commit -q -m "$name work"
  fi
  data_commit "$name"
}

# A. Default archive with unmerged work. Branch deleted, backup ref kept, checkout directory removed.
mkctx alpha 1
(cd "$S/wt/alpha" && "$BIN/ctx-archive" alpha --abandoned >/dev/null 2>&1)
rm -rf "$S/wt/alpha"
# B. Default archive without commits, directory left on disk with an untracked file.
mkctx beta 0
echo scratch > "$S/wt/beta/notes.txt"
(cd "$S/wt/beta" && "$BIN/ctx-archive" beta --abandoned >/dev/null 2>&1)
# C. Archive with --keep-worktree.
mkctx gamma 0
(cd "$S/wt/gamma" && "$BIN/ctx-archive" gamma --abandoned --keep-worktree >/dev/null 2>&1)
# D. Default archive with unmerged work, directory left on disk.
mkctx delta 1
(cd "$S/wt/delta" && "$BIN/ctx-archive" delta --abandoned >/dev/null 2>&1)
# E. Leftover directory with unmerged work, used for the reattach rollback.
mkctx zeta 1
echo keep > "$S/wt/zeta/notes.txt"
(cd "$S/wt/zeta" && "$BIN/ctx-archive" zeta --abandoned >/dev/null 2>&1)
# F. Unmerged work and directory removed, used for the second archive cycle.
mkctx eta 1
(cd "$S/wt/eta" && "$BIN/ctx-archive" eta --abandoned >/dev/null 2>&1)
rm -rf "$S/wt/eta"
mkdir -p "$W/_archive/_dropped" && echo x > "$W/_archive/_dropped/B9-x.md"
data_commit archived
if [ -d "$W/_archive/alpha" ] && [ -d "$W/_archive/beta" ] && [ -d "$W/_archive/gamma" ] && [ -d "$W/_archive/delta" ] \
   && ! has_branch alpha && ! has_branch beta && has_branch gamma && ! has_branch delta \
   && git -C "$P" rev-parse -q --verify refs/z-agent/archived/repo/alpha >/dev/null \
   && git -C "$P" rev-parse -q --verify refs/z-agent/archived/repo/delta >/dev/null \
   && [ -d "$S/wt/beta" ] && [ ! -e "$S/wt/beta/.git" ]; then
  ok "fixtures archived"; else bad "fixtures"; fi

# --list
rs -w repo --list
if [ $rc -eq 0 ] && grep -q '^ctx-restore: 6 archived contexts in repo' <<<"$out" \
   && grep -qF "  alpha  [abandoned, updated $T, branch alpha (backup ref)]" <<<"$out" \
   && grep -qF "  beta  [abandoned, updated $T, branch beta (from main)]" <<<"$out" \
   && grep -qF "  gamma  [abandoned, updated $T, branch gamma (local branch)]" <<<"$out" \
   && ! grep -q '_dropped' <<<"$out"; then
  ok "--list shows archives with branch sources and skips non-contexts"; else bad "--list rc=$rc $out"; fi

# Refusals change nothing.
before=$(snap)
rs -w repo alpha
r1=$rc o1=$out
rs -w repo nope --reason x
r2=$rc o2=$out
rs -w repo alpha --reason x --worktree "$S/new/other"
r3=$rc o3=$out
if [ $r1 -ne 0 ] && grep -q -- '--reason is required' <<<"$o1" \
   && [ $r2 -ne 0 ] && grep -q 'archive not found' <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'checkout directory name other does not match context alpha' <<<"$o3" \
   && [ "$(snap)" = "$before" ] && [ ! -e "$S/new/other" ]; then
  ok "missing reason, unknown archive, and mismatched directory name stop without changes"; else bad "refusals $r1 $r2 $r3 $o1 $o2 $o3"; fi

# Another repository and a non-empty directory inside a work tree are refused.
mkdir -p "$S/o/alpha" && git init -q "$S/o/alpha"
rs -w repo alpha --reason x --worktree "$S/o/alpha"
r2=$rc o2=$out
mkdir -p "$P/sub/alpha" && echo y > "$P/sub/alpha/y"
rs -w repo alpha --reason x --worktree "$P/sub/alpha"
r3=$rc o3=$out
if [ $r2 -ne 0 ] && grep -q 'belongs to another repository' <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'is inside another git work tree' <<<"$o3" \
   && [ "$(snap)" = "$before" ]; then
  ok "another repository and a path inside a work tree are refused"; else bad "foreign paths $r2 $r3 $o2 $o3"; fi
rm -rf "$P/sub" "$S/o"

# Failed commit undoes the branch, the worktree, the backup ref move, the binding, and the move.
mkdir -p "$S/hooks" && printf '#!/bin/sh\nexit 1\n' > "$S/hooks/pre-commit" && chmod +x "$S/hooks/pre-commit"
OLD_HOOKS=$(git -C "$Z_AGENT_CONTEXT" config core.hooksPath || true)
git -C "$Z_AGENT_CONTEXT" config core.hooksPath "$S/hooks"
before=$(snap)
cp "$W/_archive/alpha/HANDOFF.md" "$S/alpha.before"
rs -w repo alpha --reason "retry" --worktree "$S/new/alpha"
if [ -n "$OLD_HOOKS" ]; then git -C "$Z_AGENT_CONTEXT" config core.hooksPath "$OLD_HOOKS"; else git -C "$Z_AGENT_CONTEXT" config --unset core.hooksPath; fi
# Reattach rollback must leave the leftover directory exactly as it was.
(cd "$S/wt/zeta" && ls -A && cat ./*) > "$S/zeta.ls"
rs_out=$out rs_rc=$rc
git -C "$Z_AGENT_CONTEXT" config core.hooksPath "$S/hooks"
rs -w repo zeta --reason "retry" --worktree "$S/wt/zeta"
if [ -n "$OLD_HOOKS" ]; then git -C "$Z_AGENT_CONTEXT" config core.hooksPath "$OLD_HOOKS"; else git -C "$Z_AGENT_CONTEXT" config --unset core.hooksPath; fi
if [ $rc -ne 0 ] && grep -q 'every change was undone' <<<"$out" && [ ! -e "$S/wt/zeta/.git" ] \
   && (cd "$S/wt/zeta" && ls -A && cat ./*) | cmp -s - "$S/zeta.ls" && [ "$(cat "$S/wt/zeta/notes.txt")" = keep ] \
   && [ ! -d "$P/.git/worktrees/zeta" ] && ! has_branch zeta && [ -d "$W/_archive/zeta" ] && [ "$(snap)" = "$before" ]; then
  ok "failed reattach leaves the leftover directory untouched"; else bad "reattach rollback rc=$rc $out"; fi
out=$rs_out rc=$rs_rc
if [ $rc -ne 0 ] && grep -q 'every change was undone' <<<"$out" \
   && [ -d "$W/_archive/alpha" ] && [ ! -e "$W/alpha" ] && cmp -s "$S/alpha.before" "$W/_archive/alpha/HANDOFF.md" \
   && [ ! -e "$W/_archive/alpha/history/$T-restore-from-archive.md" ] \
   && ! has_branch alpha && [ ! -e "$S/new/alpha" ] && [ -z "$(bnd "$S/new/alpha")" ] && [ "$(snap)" = "$before" ]; then
  ok "failed commit undoes every change"; else bad "rollback rc=$rc $out"; fi

# New worktree from main when the directory is gone. The backup ref moves aside and its commits are reported.
ASHA=$(git -C "$P" rev-parse refs/z-agent/archived/repo/alpha)
AK=refs/z-agent/restored/repo/alpha/$ASHA
rs -w repo alpha --reason "bug came back" --worktree "$S/new/alpha"
A=$W/alpha
if [ $rc -eq 0 ] && [ -d "$A" ] && [ ! -e "$W/_archive/alpha" ] && [ "$(fm "$A/HANDOFF.md" status)" = active ] \
   && [ "$(last_msg)" = "repo/alpha: restore from _archive/alpha" ] && [ -z "$(data_status)" ] \
   && [ "$(git -C "$S/new/alpha" symbolic-ref --short HEAD)" = alpha ] \
   && [ "$(git -C "$P" rev-parse alpha)" = "$(git -C "$P" rev-parse main)" ] \
   && [ -z "$(git -C "$P" config branch.alpha.remote || true)" ] \
   && [ "$(bnd "$S/new/alpha")" = "$A" ] \
   && ! git -C "$P" rev-parse -q --verify refs/z-agent/archived/repo/alpha >/dev/null \
   && [ "$(git -C "$P" rev-parse "$AK")" = "$ASHA" ] \
   && grep -qF "ctx-restore: created worktree $S/new/alpha (created alpha from main" <<<"$out" \
   && grep -qF "ctx-restore: $AK has 1 commits not in alpha. Apply with: git -C $S/new/alpha cherry-pick HEAD..$AK" <<<"$out" \
   && grep -qxF -- "- Backup ref: $AK keeps the archive-time commit ${ASHA:0:7} (moved from refs/z-agent/archived/repo/alpha)" "$A/history/$T-restore-from-archive.md" \
   && grep -qxF "# $T — Restored from _archive/alpha" "$A/history/$T-restore-from-archive.md" \
   && grep -qxF "> bug came back" "$A/history/$T-restore-from-archive.md" \
   && grep -qxF -- "- Previous status: abandoned" "$A/history/$T-restore-from-archive.md"; then
  ok "restore creates a worktree from main and moves the backup ref aside"; else bad "new worktree rc=$rc $out"; fi
st "$S/new/alpha" --session s-alpha2
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/alpha" ]; then
  ok "ctx-start attaches the restored context"; else bad "attach rc=$rc $out"; fi

# Stub herdr. HERDR_FAIL makes it fail the way the real CLI does, with a JSON error on stderr.
mkdir -p "$S/stubs"
cat >"$S/stubs/herdr" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >"$S/herdr.log"
if [ -n "\${HERDR_FAIL:-}" ]; then echo '{"error":"no socket"}' >&2; exit 1; fi
echo '{}'
EOF
chmod +x "$S/stubs/herdr"

# A leftover directory with no commits is reattached in place from main, files untouched.
# A herdr failure is reported without undoing the committed restore.
HERDR_ENV=1 HERDR_FAIL=1 PATH="$S/stubs:$PATH" rs -w repo beta --reason "again" --worktree "$S/wt/beta"
if [ $rc -eq 0 ] && [ -e "$S/wt/beta/.git" ] && [ "$(git -C "$S/wt/beta" symbolic-ref --short HEAD)" = beta ] \
   && [ "$(git -C "$S/wt/beta" status --porcelain)" = "?? notes.txt" ] && [ "$(cat "$S/wt/beta/notes.txt")" = scratch ] \
   && [ "$(bnd "$S/wt/beta")" = "$W/beta" ] \
   && grep -qF "ctx-restore: reattached $S/wt/beta without touching its files (created beta from main" <<<"$out" \
   && grep -qxF "ctx-restore: herdr could not open $S/wt/beta ({\"error\":\"no socket\"}). Run: herdr worktree open --cwd $P --path $S/wt/beta" <<<"$out" \
   && ! grep -q 'files differ' <<<"$out"; then
  ok "leftover directory is reattached from main"; else bad "reattach rc=$rc $out"; fi

# A leftover directory with unmerged work is reattached from the backup ref so files match HEAD.
# Inside herdr the checkout opens under the repo's workspace.
rm -f "$S/herdr.log"
HERDR_ENV=1 PATH="$S/stubs:$PATH" rs -w repo delta --reason "again" --worktree "$S/wt/delta"
if [ $rc -eq 0 ] && [ "$(git -C "$S/wt/delta" symbolic-ref --short HEAD)" = delta ] \
   && [ "$(cat "$S/herdr.log" 2>/dev/null)" = "worktree open --cwd $P --path $S/wt/delta --no-focus" ] \
   && grep -qxF "ctx-restore: opened $S/wt/delta in herdr under the $P workspace" <<<"$out" \
   && [ -z "$(git -C "$S/wt/delta" status --porcelain)" ] \
   && [ -z "$(git -C "$P" for-each-ref refs/z-agent/archived/repo/delta refs/z-agent/restored/repo/delta)" ] \
   && grep -qF "(created delta from backup ref refs/z-agent/archived/repo/delta)" <<<"$out" \
   && grep -qF "ctx-restore: deleted refs/z-agent/archived/repo/delta because delta already contains" <<<"$out" \
   && ! grep -q 'commits not in delta' <<<"$out"; then
  ok "leftover directory is reattached from the backup ref, which is then deleted as redundant"; else bad "reattach backup rc=$rc $out"; fi

# ctx-start in a kept worktree offers Restore, and the restore binds the checkout as is.
st "$S/wt/gamma" --session s-g2
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: confirm starting fresh (repo/gamma, archived context matches this checkout)" ] \
   && grep -qxF "  Restore gamma here: run $B/ctx-restore -w repo gamma --worktree $S/wt/gamma --reason \"<why, in the user's words>\", then run $B/ctx-start --session s-g2" <<<"$out" \
   && grep -qxF "  Start fresh: run $B/ctx-start --session s-g2 --existing fresh" <<<"$out"; then
  ok "archived prompt offers Restore"; else bad "prompt rc=$rc $out"; fi
HEAD_G=$(git -C "$S/wt/gamma" rev-parse HEAD)
rm -f "$S/herdr.log"
RS_DIR="$S/wt/gamma" rs gamma --reason "keep going" --worktree "$S/wt/gamma"
if [ $rc -eq 0 ] && [ "$(bnd "$S/wt/gamma")" = "$W/gamma" ] && [ "$(git -C "$S/wt/gamma" rev-parse HEAD)" = "$HEAD_G" ] \
   && grep -qF "ctx-restore: attached existing checkout $S/wt/gamma" <<<"$out" \
   && [ ! -e "$S/herdr.log" ] && ! grep -q herdr <<<"$out"; then
  ok "existing worktree is bound without git changes (workspace from cwd)"; else bad "bind rc=$rc $out"; fi
st "$S/wt/gamma" --session s-g2
if [ $rc -eq 0 ] && [ "$(first "$out")" = "ctx-start: repo/gamma" ]; then
  ok "ctx-start attaches after restore from the prompt"; else bad "attach gamma rc=$rc $out"; fi

# Destination taken, branch used elsewhere, and a worktree on another branch are refused.
mkdir -p "$W/_archive/alpha-2" && cp "$W/alpha/HANDOFF.md" "$W/_archive/alpha-2/HANDOFF.md"
mkdir -p "$W/_archive/eps" && sed 's/^branch_dir: alpha/branch_dir: eps/' "$W/alpha/HANDOFF.md" > "$W/_archive/eps/HANDOFF.md"
git -C "$P" worktree add -q -b other "$S/wt2/eps" main
data_commit extra
rs -w repo --list
if [ $rc -eq 0 ] && grep -qF "  alpha-2 -> alpha (name taken by an active context)  [" <<<"$out" \
   && grep -qF "  eps  [" <<<"$out"; then ok "--list notes renamed and taken names"; else bad "--list rename notes $out"; fi
before=$(snap)
rs -w repo alpha-2 --reason x
r1=$rc o1=$out
rs -w repo eps --reason x --worktree "$S/wt3/eps"
r2=$rc o2=$out
rs -w repo eps --reason x --worktree "$S/wt2/eps"
r3=$rc o3=$out
if [ $r1 -ne 0 ] && grep -q 'repo/alpha already exists' <<<"$o1" \
   && [ $r2 -ne 0 ] && grep -qF "branch alpha is checked out at $S/new/alpha" <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'is on other, not HANDOFF branch alpha' <<<"$o3" \
   && [ "$(snap)" = "$before" ]; then
  ok "taken name, branch in use, and wrong branch stop without changes"; else bad "conflicts $r1 $r2 $r3 $o1 $o2 $o3"; fi

# A leftover local branch is reused, and today's history file gets a numbered H1.
git -C "$P" worktree remove --force "$S/new/alpha"
rm -rf "$W/_archive/alpha-2"
(cd /tmp && "$BIN/ctx-archive" -w repo alpha --abandoned >/dev/null 2>&1)
git -C "$P" branch alpha main 2>/dev/null || true
data_commit rearchive
rs -w repo alpha --reason "third time" --worktree "$S/new2/alpha"
if [ $rc -eq 0 ] && grep -qF "(reused local branch alpha)" <<<"$out" \
   && grep -qxF "# $T (2) — Restored from _archive/alpha" "$W/alpha/history/$T-restore-from-archive.md"; then
  ok "leftover local branch is reused and history appends a numbered entry"; else bad "reuse rc=$rc $out"; fi

# Second cycle. Work continues, the context is archived again, and the next restore finds the new backup.
rs -w repo eta --reason "first" --worktree "$S/new/eta"
r1=$rc
echo more > "$S/new/eta/more.txt" && git -C "$S/new/eta" add more.txt && git -C "$S/new/eta" commit -q -m more
E2=$(git -C "$S/new/eta" rev-parse HEAD)
data_commit eta-work
(cd "$S/new/eta" && "$BIN/ctx-archive" eta --abandoned >/dev/null 2>&1)
data_commit eta-archive
r2=$([ "$(git -C "$P" rev-parse refs/z-agent/archived/repo/eta 2>/dev/null)" = "$E2" ] && echo 0 || echo 1)
rs -w repo eta --reason "second" --worktree "$S/new/eta"
if [ $r1 -eq 0 ] && [ "$r2" = 0 ] && [ $rc -eq 0 ] && [ "$(git -C "$P" rev-parse eta)" = "$E2" ] \
   && [ -z "$(git -C "$S/new/eta" status --porcelain)" ] \
   && [ -z "$(git -C "$P" for-each-ref refs/z-agent/archived/repo/eta)" ] \
   && [ "$(git -C "$P" for-each-ref --format='%(refname)' refs/z-agent/restored/repo/eta | wc -l | tr -d ' ')" = 1 ]; then
  ok "a second archive cycle keeps a findable backup ref"; else bad "cycle r1=$r1 r2=$r2 rc=$rc $out"; fi

# A topic restores data only and refuses --worktree.
D=$S/plain
mkdir -p "$D"
(cd "$D" && "$BIN/ctx-init" --on --topic notes >/dev/null 2>&1)
TW=$(python3 "$BIN/_ctx_links.py" get "$D" dir)
data_commit topic
(cd "$D" && "$BIN/ctx-archive" --topic notes --abandoned >/dev/null 2>&1)
RS_DIR=$D rs notes --reason x --worktree "$S/wt4/notes"
r1=$rc o1=$out
RS_DIR=$D rs notes --reason "need it"
if [ $r1 -ne 0 ] && grep -q -- '--worktree is only for worktree contexts' <<<"$o1" \
   && [ $rc -eq 0 ] && [ -d "$TW/notes" ] && [ "$(fm "$TW/notes/HANDOFF.md" status)" = active ] \
   && grep -qF -- "--topic notes" <<<"$out" && [ -z "$(data_status)" ]; then
  ok "topic restores without a checkout"; else bad "topic r1=$r1 $o1 rc=$rc $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
