#!/usr/bin/env bash
# Test ctx-archive impact gate, branch protection (detached HEAD, main branches), backup refs, failure rollback, and ctx-save --archived.
#
# Usage  tests/test_archive_save.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
trap 'rm -rf "$S"' EXIT
DATA=$S/ctx
export Z_AGENT_CONTEXT=$DATA
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init
mkdir -p "$DATA/workspaces/demo"
git init -q -b main "$DATA"
cat > "$DATA/workspaces/demo/workspace.json" <<EOF
{"path": "$S/repo", "main_branch": "main"}
EOF
mkctx() {
  local d=$DATA/workspaces/demo/$1
  mkdir -p "$d/history"
  printf -- '---\nbranch: %s\nstatus: active\nupdated: 2000-01-01\n---\n' "$1" > "$d/HANDOFF.md"
  printf '# day\n' > "$d/history/2026-01-01-x.md"
  git -C "$S/repo" worktree add -q -b "$1" "$S/wt/$1" main
  ln -s "$d" "$S/wt/$1/.agent-context"
}
for b in b1 b2 b3 b4 b5 b6 b7 b8 b9 b10; do mkctx $b; done
git -C "$DATA" add -A && git -C "$DATA" commit -q -m seed

# --merged without impact entry stops without mutating anything.
out=$("$BIN/ctx-archive" -w demo b1 --merged 2>&1); rc=$?
if [ $rc -ne 0 ] && [ -d "$DATA/workspaces/demo/b1" ] && [ -e "$S/wt/b1/.git" ] \
   && grep -q 'status: active' "$DATA/workspaces/demo/b1/HANDOFF.md" \
   && [ -z "$(git -C "$DATA" status --porcelain)" ]; then
  ok "archive stops when --merged has no impact entry"; else bad "archive impact gate rc=$rc $out"; fi

# --merged rejects colonless headings, fenced headings, and incomplete impact entries without mutating.
before_b1=$(git -C "$DATA" rev-parse HEAD)
cat >> "$DATA/workspaces/demo/b1/history/2026-01-01-x.md" <<'EOF'

```markdown
## ★ Impact: fenced example
- KR: hygiene
- Change: Measured — fenced
- Evidence: PR #0
```

## ★ Impact Missing colon

- KR: hygiene
- Change: Measured — no colon
- Evidence: PR #1
EOF
out=$("$BIN/ctx-archive" -w demo b1 --merged 2>&1); rc=$?
if [ $rc -ne 0 ] && [ -d "$DATA/workspaces/demo/b1" ] && [ -e "$S/wt/b1/.git" ] \
   && grep -q 'missing a colon' <<<"$out" && [ "$(git -C "$DATA" rev-parse HEAD)" = "$before_b1" ]; then
  ok "archive rejects colonless and fenced impact headings without mutating"; else bad "archive colonless rc=$rc $out"; fi

printf '# day\n\n## ★ Impact: x\n' > "$DATA/workspaces/demo/b1/history/2026-01-01-x.md"
out=$("$BIN/ctx-archive" -w demo b1 --merged 2>&1); rc=$?
if [ $rc -ne 0 ] && [ -d "$DATA/workspaces/demo/b1" ] && [ -e "$S/wt/b1/.git" ] \
   && grep -q 'missing KR field' <<<"$out" && grep -q 'missing Change field' <<<"$out" \
   && grep -q 'missing Evidence field' <<<"$out" && [ "$(git -C "$DATA" rev-parse HEAD)" = "$before_b1" ]; then
  ok "archive rejects incomplete impact entry without mutating"; else bad "archive incomplete impact rc=$rc $out"; fi

# Recording a valid impact entry allows archiving.
printf '# day\n\n## ★ Impact: x\n\n- KR: hygiene\n- Change: Measured — done\n- Evidence: PR #1\n' > "$DATA/workspaces/demo/b1/history/2026-01-01-x.md"
today=$(date +%F)
# A broken impact written today still blocks even when an earlier valid entry exists.
printf '# today\n\n## ★ Impact: broken today\n\n- KR: bad-kr\n- Change: nope\n' > "$DATA/workspaces/demo/b1/history/$today-bad.md"
out=$("$BIN/ctx-archive" -w demo b1 --merged 2>&1); rc=$?
if [ $rc -ne 0 ] && [ -d "$DATA/workspaces/demo/b1" ] && grep -q 'invalid KR' <<<"$out" \
   && grep -q 'Measured or Estimated' <<<"$out" && grep -q 'missing Evidence field' <<<"$out"; then
  ok "archive rejects malformed impact entry written today even with an older valid entry"
else bad "archive today broken rc=$rc $out"; fi
rm -f "$DATA/workspaces/demo/b1/history/$today-bad.md"

# A broken legacy entry from a past day warns but does not block when today has a valid entry.
printf '# old\n\n## ★ Impact: legacy\n\n- Evidence: old\n' > "$DATA/workspaces/demo/b1/history/2026-01-01-x.md"
printf '# today\n\n## ★ Impact: valid\n\n- KR: hygiene\n- Change: Measured — done\n- Evidence: PR #1\n' > "$DATA/workspaces/demo/b1/history/$today-good.md"
out=$("$BIN/ctx-archive" -w demo b1 --merged 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ -d "$DATA/workspaces/demo/_archive/b1" ] && [ ! -e "$S/wt/b1/.git" ] \
   && [ "$msg" = "demo/b1: archive (merged)" ] && grep -q 'warning:' <<<"$out"; then
  ok "archive succeeds with valid impact and warns about past malformed entry"; else bad "archive with impact rc=$rc msg=$msg $out"; fi

# --no-impact bypasses the gate and marks the commit message.
out=$("$BIN/ctx-archive" -w demo b2 --merged --no-impact 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b2: archive (merged, no-impact)" ] && grep -q 'no-impact' <<<"$out"; then
  ok "archive --no-impact"; else bad "archive --no-impact rc=$rc msg=$msg $out"; fi

# --abandoned bypasses the impact gate.
out=$("$BIN/ctx-archive" -w demo b3 --abandoned 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b3: archive (abandoned)" ]; then
  ok "archive abandoned"; else bad "archive abandoned rc=$rc msg=$msg $out"; fi

# Detached HEAD detaches the worktree without deleting the HANDOFF branch.
git -C "$S/wt/b4" checkout -q --detach
out=$("$BIN/ctx-archive" -w demo b4 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$S/wt/b4/.git" ] && git -C "$S/repo" rev-parse -q --verify refs/heads/b4 >/dev/null \
   && grep -qxF 'ctx-archive: checkout is at detached HEAD, so HANDOFF branch b4 was not deleted.' <<<"$out" \
   && ! grep -q '^ctx-archive: deleted branch' <<<"$out"; then
  ok "archive detached HEAD detaches without deleting branch"; else bad "archive detached HEAD rc=$rc $out"; fi

# Commit a file in a context's worktree and print the new HEAD.
work() {
  echo "$1" > "$S/wt/$1/$1.txt"
  git -C "$S/wt/$1" add "$1.txt" && git -C "$S/wt/$1" commit -q -m "$1" && git -C "$S/wt/$1" rev-parse HEAD
}
ref() { git -C "$S/repo" rev-parse -q --verify "$1"; }
AR=refs/z-agent/archived/demo

# Tips that main contains (b7 and the archives above) leave no backup ref.
work b7 > /dev/null && git -C "$S/repo" merge -q --ff-only b7
out=$("$BIN/ctx-archive" -w demo b7 --merged --no-impact 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/b7 > /dev/null && [ -z "$(git -C "$S/repo" for-each-ref refs/z-agent)" ] \
   && ! grep -q 'refs/z-agent' <<<"$out"; then
  ok "archive deletes a merged branch without a backup ref"; else bad "archive merged backup rc=$rc $out"; fi

# An unmerged tip stays reachable after branch -D.
tip=$(work b5)
out=$("$BIN/ctx-archive" -w demo b5 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/b5 > /dev/null && [ "$(ref $AR/b5)" = "$tip" ] \
   && grep -qxF "ctx-archive: backed up unmerged commit $tip as $AR/b5" <<<"$out" \
   && grep -qxF "ctx-archive: restore with: git -C $S/repo branch b5 $AR/b5" <<<"$out"; then
  ok "archive backs up an unmerged branch tip"; else bad "archive unmerged tip=$tip rc=$rc $out"; fi

# A detached HEAD commit stays reachable after the detach.
git -C "$S/wt/b6" checkout -q --detach && tip=$(work b6)
out=$("$BIN/ctx-archive" -w demo b6 --merged --no-impact 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$S/wt/b6/.git" ] && ref refs/heads/b6 > /dev/null && [ "$(ref $AR/b6)" = "$tip" ] \
   && grep -qxF "ctx-archive: restore with: git -C $S/repo branch <name> $AR/b6" <<<"$out"; then
  ok "archive backs up a detached HEAD commit"; else bad "archive detached commit tip=$tip rc=$rc $out"; fi

# The branch's own tracking ref is deleted with it, so it does not count as a copy.
tip=$(work b8) && git -C "$S/repo" update-ref refs/remotes/origin/b8 "$tip"
out=$("$BIN/ctx-archive" -w demo b8 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/remotes/origin/b8 > /dev/null && [ "$(ref $AR/b8)" = "$tip" ]; then
  ok "archive backs up a tip held only by its own tracking ref"; else bad "archive own tracking ref rc=$rc $out"; fi

# Another remote-tracking ref holds the tip, so no backup is needed.
tip=$(work b9) && git -C "$S/repo" update-ref refs/remotes/origin/review-b9 "$tip"
out=$("$BIN/ctx-archive" -w demo b9 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/b9 > /dev/null && ! ref $AR/b9 > /dev/null; then
  ok "archive skips the backup when another remote-tracking ref holds the tip"; else bad "archive remote copy rc=$rc $out"; fi

# An existing backup ref is never overwritten. The new backup falls back to the commit SHA.
old=$(ref refs/heads/main) && git -C "$S/repo" update-ref $AR/b10 "$old" && tip=$(work b10)
out=$("$BIN/ctx-archive" -w demo b10 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(ref $AR/b10)" = "$old" ] && [ "$(ref refs/z-agent/archived/$tip)" = "$tip" ]; then
  ok "archive keeps an existing backup ref and falls back to the SHA"; else bad "archive backup collision rc=$rc $out"; fi

# Link a context to the existing checkout $S/wt/<name>.
linkctx() {
  local d=$DATA/workspaces/$1/$2
  mkdir -p "$d" && printf -- '---\nbranch: %s\nstatus: active\nupdated: 2000-01-01\n---\n' "$3" > "$d/HANDOFF.md"
  ln -s "$d" "$S/wt/$2/.agent-context"
}
kept() { grep -qxF "ctx-archive: HANDOFF branch $1 is a main branch (main_branch, repo HEAD or origin/HEAD), so it was not deleted." <<<"$out"; }

# main_branch names another branch, so only the HEAD check can keep the bare repo's main.
BARE=$S/bare.git
git init -q --bare -b main "$BARE" && git -C "$S/repo" push -q "$BARE" main
mkdir -p "$DATA/workspaces/bare"
printf '{"path": "%s", "main_branch": "develop"}\n' "$BARE" > "$DATA/workspaces/bare/workspace.json"
git --git-dir="$BARE" worktree add -q "$S/wt/bmain" main && linkctx bare bmain main && tip=$(work bmain)
out=$("$BIN/ctx-archive" -w bare bmain --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$S/wt/bmain/.git" ] && [ "$(git --git-dir="$BARE" rev-parse -q --verify main)" = "$tip" ] \
   && [ -z "$(git --git-dir="$BARE" for-each-ref refs/z-agent)" ] && kept main; then
  ok "archive keeps a bare repo's HEAD branch without a backup ref"; else bad "archive bare HEAD rc=$rc $out"; fi

mkctx trunk && git -C "$S/repo" update-ref refs/remotes/origin/trunk "$(ref refs/heads/trunk)" \
  && git -C "$S/repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
out=$("$BIN/ctx-archive" -w demo trunk --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$S/wt/trunk/.git" ] && ref refs/heads/trunk > /dev/null \
   && ref refs/remotes/origin/trunk > /dev/null && kept trunk; then
  ok "archive keeps the branch origin/HEAD points to"; else bad "archive origin/HEAD rc=$rc $out"; fi

git -C "$S/repo" switch -q -c dev && git -C "$S/repo" worktree add -q "$S/wt/onmain" main && linkctx demo onmain main
tip=$(ref refs/heads/main) && git -C "$S/repo" update-ref refs/remotes/origin/main "$tip"
out=$("$BIN/ctx-archive" -w demo onmain --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$S/wt/onmain/.git" ] && [ "$(ref refs/heads/main)" = "$tip" ] \
   && [ "$(ref refs/remotes/origin/main)" = "$tip" ] && kept main; then
  ok "archive keeps main_branch and its tracking ref when a linked worktree has it checked out"
else bad "archive main_branch rc=$rc $out"; fi

# Everything a failed archive must leave as it was.
snap() {
  git -C "$DATA" status --porcelain; git -C "$DATA" rev-parse HEAD; cksum < "$DATA/workspaces/demo/$1/HANDOFF.md"
  readlink "$S/wt/$1/.agent-context"; cat "$S/wt/$1/.git"; git -C "$S/repo" for-each-ref; ls "$DATA/workspaces/demo/_archive"
}
fresh() { mkctx "$1" && git -C "$DATA" add -A && git -C "$DATA" commit -q -m "$1"; }

fresh d1 && work d1 > /dev/null && echo dirty >> "$S/wt/d1/d1.txt"
before=$(snap d1)
out=$("$BIN/ctx-archive" -w demo d1 --abandoned 2>&1); rc=$?
if [ $rc -ne 0 ] && [ "$(snap d1)" = "$before" ] && grep -q 'uncommitted changes' <<<"$out"; then
  ok "archive stops on a dirty checkout without changing anything"; else bad "archive dirty rc=$rc $out"; fi
git -C "$S/wt/d1" checkout -q -- d1.txt
out=$("$BIN/ctx-archive" -w demo d1 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -d "$DATA/workspaces/demo/_archive/d1" ] && [ ! -e "$S/wt/d1/.git" ]; then
  ok "archive succeeds on retry once the checkout is clean"; else bad "archive retry rc=$rc $out"; fi

fresh d2 && head -c 6000000 /dev/zero > "$DATA/workspaces/demo/d2/history/big.bin"
before=$(snap d2)
out=$("$BIN/ctx-archive" -w demo d2 --abandoned 2>&1); rc=$?
if [ $rc -ne 0 ] && [ "$(snap d2)" = "$before" ] && grep -qF 'workspaces/demo/d2/history/big.bin' <<<"$out"; then
  ok "archive stops on a file over the commit size limit"; else bad "archive big file rc=$rc $out"; fi
rm -f "$DATA/workspaces/demo/d2/history/big.bin"

fresh d3 && printf -- '---\nbranch: d3\nstatus: active\n---\n' > "$DATA/workspaces/demo/d3/HANDOFF.md" \
  && git -C "$DATA" commit -q -am "d3 without updated"
before=$(snap d3)
out=$("$BIN/ctx-archive" -w demo d3 --abandoned 2>&1); rc=$?
if [ $rc -ne 0 ] && [ "$(snap d3)" = "$before" ] && grep -q 'updated:' <<<"$out"; then
  ok "archive stops on a HANDOFF without updated:"; else bad "archive missing key rc=$rc $out"; fi

# The unsaved HANDOFF edit and the backup ref for the unmerged tip must also come back.
fresh d4 && work d4 > /dev/null && echo note >> "$DATA/workspaces/demo/d4/HANDOFF.md"
mkdir -p "$S/hooks" && printf '#!/bin/sh\necho "test hook rejects" >&2\nexit 1\n' > "$S/hooks/pre-commit" \
  && chmod +x "$S/hooks/pre-commit" && git -C "$DATA" config core.hooksPath "$S/hooks"
before=$(snap d4)
out=$("$BIN/ctx-archive" -w demo d4 --abandoned 2>&1); rc=$?
git -C "$DATA" config --unset core.hooksPath
if [ $rc -ne 0 ] && [ "$(snap d4)" = "$before" ] && grep -q 'test hook rejects' <<<"$out" && grep -q 'undone' <<<"$out"; then
  ok "archive undoes the move when the commit fails"; else bad "archive rollback rc=$rc $out"; fi

# * in a context name stays literal. Archiving a never committed d* passes the size check and commits
# only itself, though sibling d4 has a big file and its unsaved HANDOFF note from above.
D=$DATA/workspaces/demo
mkdir -p "$D/d*/history" && printf -- '---\nbranch: dstar\nstatus: active\nupdated: 2000-01-01\n---\n' > "$D/d*/HANDOFF.md" \
  && git -C "$S/repo" worktree add -q -b dstar "$S/wt/d*" main && ln -s "$D/d*" "$S/wt/d*/.agent-context"
head -c 6000000 /dev/zero > "$D/d4/big.bin"
out=$("$BIN/ctx-archive" -w demo 'd*' --abandoned 2>&1); rc=$?
files=$(git -C "$DATA" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$files" = "workspaces/demo/_archive/d*/HANDOFF.md" ] && [ ! -e "$S/wt/d*/.git" ] \
   && [ "$(git -C "$DATA" status --porcelain -- workspaces/demo/d4)" = " M workspaces/demo/d4/HANDOFF.md"$'\n'"?? workspaces/demo/d4/big.bin" ]; then
  ok "archive of a context named with * leaves its siblings alone"; else bad "archive glob name rc=$rc files=[$files] $out"; fi
rm -f "$D/d4/big.bin"

echo extra >> "$D/_archive/d*/HANDOFF.md" && echo other >> "$D/_archive/d1/HANDOFF.md"
out=$(cd /tmp && "$BIN/ctx-save" --archived 'demo/d*' "backfill" 2>&1); rc=$?
files=$(git -C "$DATA" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$files" = "workspaces/demo/_archive/d*/HANDOFF.md" ] \
   && [ "$(git -C "$DATA" status --porcelain -- workspaces/demo/_archive/d1)" = " M workspaces/demo/_archive/d1/HANDOFF.md" ]; then
  ok "save --archived treats * in the name literally"; else bad "save --archived glob name rc=$rc files=[$files] $out"; fi
git -C "$DATA" checkout -q -- workspaces/demo/_archive/d1

# --archived commits only the targeted archive and leaves other dirty archives alone.
echo extra >> "$DATA/workspaces/demo/_archive/b1/history/2026-01-01-x.md"
echo other >> "$DATA/workspaces/demo/_archive/b2/history/2026-01-01-x.md"
out=$(cd /tmp && "$BIN/ctx-save" --archived demo/b1 "backfill" 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
files=$(git -C "$DATA" show --name-only --format= HEAD)
dirty=$(git -C "$DATA" status --porcelain)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b1: backfill" ] \
   && [ "$files" = "workspaces/demo/_archive/b1/history/2026-01-01-x.md" ] \
   && grep -q '_archive/b2' <<<"$dirty"; then
  ok "save --archived isolates scope"; else bad "save --archived rc=$rc msg=$msg files=$files dirty=$dirty $out"; fi

# Clean archive reports no changes.
out=$(cd /tmp && "$BIN/ctx-save" --archived demo/b1 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'no changes' <<<"$out"; then
  ok "save --archived no changes"; else bad "save --archived no changes rc=$rc $out"; fi

# Reject malformed or escaping --archived arguments.
for a in "demo" "demo/" "/b1" "demo/../b2" "../demo/b1" "demo/b1/x" "./b1" "demo/nope" ""; do
  out=$(cd /tmp && "$BIN/ctx-save" --archived "$a" 2>&1); rc=$?
  if [ $rc -ne 0 ]; then ok "save --archived rejects '$a'"; else bad "save --archived accepted '$a' $out"; fi
done
out=$(cd /tmp && "$BIN/ctx-save" --archived 2>&1); rc=$?
if [ $rc -ne 0 ]; then ok "save --archived rejects missing arg"; else bad "save --archived missing arg $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
