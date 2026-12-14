#!/usr/bin/env bash
# Test ctx-archive impact gate, branch protection (detached HEAD, main branches), backup refs, failure rollback, and ctx-save --archived.
#
# Usage  tests/test_archive_save.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
DATA=$S/ctx
export HOME=$S/home GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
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
  python3 "$BIN/_ctx_links.py" set "$S/wt/$1" worktree demo "$d"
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

# --abandoned bypasses the impact gate and clears any stale pending bootstrap marker.
mkdir -p "$DATA/.git/ctx-pending/demo"
printf '%s\n' "$S/wt/b3" > "$DATA/.git/ctx-pending/demo/b3"
out=$("$BIN/ctx-archive" -w demo b3 --abandoned 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b3: archive (abandoned)" ] && [ ! -e "$DATA/.git/ctx-pending/demo/b3" ]; then
  ok "archive abandoned clears stale pending marker"; else bad "archive abandoned rc=$rc msg=$msg $out"; fi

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
  python3 "$BIN/_ctx_links.py" set "$S/wt/$2" worktree "$1" "$d"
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
  python3 "$BIN/_ctx_links.py" get "$S/wt/$1" worktree; cat "$S/wt/$1/.git"; git -C "$S/repo" for-each-ref; ls "$DATA/workspaces/demo/_archive"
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
  && git -C "$S/repo" worktree add -q -b dstar "$S/wt/d*" main && python3 "$BIN/_ctx_links.py" set "$S/wt/d*" worktree demo "$D/d*"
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

# Staging can cancel out a staged add or edit, leaving nothing to commit.
git init -q -b main "$S/srepo" && git -C "$S/srepo" commit -q --allow-empty -m init
git -C "$S/srepo" worktree add -q -b s1 "$S/wt/s1" main
git -C "$S/srepo" worktree add -q -b s2 "$S/wt/s2" main
(cd "$S/wt/s1" && "$BIN/ctx-init" >/dev/null 2>&1)
(cd "$S/wt/s2" && "$BIN/ctx-init" >/dev/null 2>&1)
S1_DIR="$(python3 "$BIN/_ctx_links.py" get "$S/wt/s1" worktree)"
S2_DIR="$(python3 "$BIN/_ctx_links.py" get "$S/wt/s2" worktree)"
S1_REL="${S1_DIR#"$DATA/"}"
S2_REL="${S2_DIR#"$DATA/"}"
SWS="${S1_REL#workspaces/}"; SWS="${SWS%%/*}"

echo sibling-wip >> "$S2_DIR/HANDOFF.md"
echo temp > "$S1_DIR/history/tmp.md"
git -C "$DATA" add -- ":(literal)$S1_REL/history/tmp.md"
rm -f "$S1_DIR/history/tmp.md"
before=$(git -C "$DATA" rev-parse HEAD)
out=$(cd "$S/wt/s1" && "$BIN/ctx-save" "retry after remove" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'no changes' <<<"$out" && ! grep -q "$S2_REL" <<<"$out" \
   && [ "$(git -C "$DATA" rev-parse HEAD)" = "$before" ] \
   && [ -z "$(git -C "$DATA" status --porcelain -- ":(literal)$S1_REL")" ]; then
  ok "save exits 0 with no changes on staged-then-deleted file without leaking sibling status"
else bad "save AD no-change rc=$rc st=[$(git -C "$DATA" status --porcelain -- ":(literal)$S1_REL")] $out"; fi

printf '# day\n' > "$S1_DIR/history/2026-01-01-x.md"
(cd "$S/wt/s1" && "$BIN/ctx-save" "seed history" >/dev/null 2>&1)
cp "$S1_DIR/history/2026-01-01-x.md" "$S/s1.orig"
echo edit >> "$S1_DIR/history/2026-01-01-x.md"
git -C "$DATA" add -- ":(literal)$S1_REL/history/2026-01-01-x.md"
cp "$S/s1.orig" "$S1_DIR/history/2026-01-01-x.md"
before=$(git -C "$DATA" rev-parse HEAD)
out=$(cd "$S/wt/s1" && "$BIN/ctx-save" "reverted staged edit" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'no changes' <<<"$out" && ! grep -q "$S2_REL" <<<"$out" \
   && [ "$(git -C "$DATA" rev-parse HEAD)" = "$before" ] \
   && [ -z "$(git -C "$DATA" status --porcelain -- ":(literal)$S1_REL")" ]; then
  ok "save exits 0 with no changes on staged-then-reverted file"
else bad "save MM no-change rc=$rc st=[$(git -C "$DATA" status --porcelain -- ":(literal)$S1_REL")] $out"; fi
git -C "$DATA" checkout -q -- ":(literal)$S2_REL/HANDOFF.md"

# Argument validation, trailing scope flags, and dash-prefixed messages after --.
echo s1-wip >> "$S1_DIR/history/2026-01-01-x.md"
before=$(git -C "$DATA" rev-parse HEAD)
bad_args=0
check_bad_save() {
  local label="$1"; shift
  local o r
  o=$(cd "$S/wt/s1" && "$BIN/ctx-save" "$@" 2>&1); r=$?
  if [ $r -eq 0 ] || [ "$(git -C "$DATA" rev-parse HEAD)" != "$before" ]; then
    echo "  accepted ($label): rc=$r $o"
    bad_args=1
  fi
}
check_bad_save "unknown long flag" --dry-run
check_bad_save "unknown short flag" -m "hi"
check_bad_save "trailing unknown flag" "msg" --bogus
check_bad_save "extra positional arg" "msg1" "msg2"
check_bad_save "workspace + archived" --workspace --archived demo/b1
check_bad_save "workspace + lesson" --workspace --lesson L1.md
check_bad_save "archived + lesson" --archived demo/b1 --lesson L1.md
check_bad_save "duplicate workspace" --workspace --workspace
check_bad_save "archived + topic" --archived demo/b1 --topic main
check_bad_save "duplicate topic" --topic a --topic b
check_bad_save "empty archived in worktree" --archived ""
check_bad_save "empty lesson in worktree" --lesson ""
check_bad_save "extra arg after --" -- "a" "b"
if [ $bad_args -eq 0 ] && [ "$(git -C "$DATA" rev-parse HEAD)" = "$before" ]; then
  ok "save rejects unknown, conflicting, duplicate, empty-value, and extra arguments"
else bad "save bad args check failed"; fi

echo trailing-arch >> "$DATA/workspaces/demo/_archive/b1/history/2026-01-01-x.md"
out=$(cd "$S/wt/s1" && "$BIN/ctx-save" "trailing arch" --archived demo/b1 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
files=$(git -C "$DATA" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$msg" = "demo/b1: trailing arch" ] \
   && [ "$files" = "workspaces/demo/_archive/b1/history/2026-01-01-x.md" ] \
   && [ -n "$(git -C "$DATA" status --porcelain -- ":(literal)$S1_REL")" ]; then
  ok "save parses --archived placed after the commit message without touching current context"
else bad "save trailing archived rc=$rc msg=$msg files=[$files] $out"; fi

out=$(cd "$S/wt/s1" && "$BIN/ctx-save" -- "-v flag fix" 2>&1); rc=$?
msg=$(git -C "$DATA" log -1 --format=%s)
if [ $rc -eq 0 ] && [ "$msg" = "$SWS/s1: -v flag fix" ]; then
  ok "save allows a dash-prefixed commit message after --"
else bad "save -- dash msg rc=$rc msg=$msg $out"; fi

# HANDOFF frontmatter writers keep CRLF and reject unclosed frontmatter.
CRLF_H="$S1_DIR/HANDOFF.md"
printf -- '---\r\nbranch: s1\r\nstatus: active\r\nupdated: 2000-01-01\r\n---\r\nbody line\r\n' > "$CRLF_H"
out=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import _ctx_core; p = _ctx_core.load_paths(quiet_overrides=True); _ctx_core.fm_set(sys.argv[2], "updated", "2026-11-23", p.data)' "$BIN" "$CRLF_H" 2>&1); rc=$?
cr_lines=$(grep -c $'\r' "$CRLF_H" || true)
tot_lines=$(wc -l < "$CRLF_H" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$cr_lines" = "$tot_lines" ] && [ "$tot_lines" = 6 ] \
   && grep -qx $'updated: 2026-11-23\r' "$CRLF_H"; then
  ok "ctx_fm_set preserves CRLF on every line"
else bad "ctx_fm_set CRLF rc=$rc cr=$cr_lines/$tot_lines $out"; fi

out=$(cd "$S/wt/s1" && "$BIN/ctx-session" crlf-sid 2>&1); rc=$?
cr_lines=$(grep -c $'\r' "$CRLF_H" || true)
tot_lines=$(wc -l < "$CRLF_H" | tr -d ' ')
if [ $rc -eq 0 ] && [ "$cr_lines" = "$tot_lines" ] && [ "$tot_lines" = 8 ] \
   && grep -qx $'  - crlf-sid\r' "$CRLF_H"; then
  ok "ctx-session preserves CRLF on every line"
else bad "ctx-session CRLF rc=$rc cr=$cr_lines/$tot_lines $out"; fi

UNCLOSED="$S/unclosed.md"
printf -- '---\nbranch: x\nstatus: active\n' > "$UNCLOSED"
out=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import _ctx_core; p = _ctx_core.load_paths(quiet_overrides=True); _ctx_core.fm_set(sys.argv[2], "updated", "2026-11-23", p.data)' "$BIN" "$UNCLOSED" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'unclosed frontmatter' <<<"$out"; then
  ok "ctx_fm_set rejects unclosed frontmatter"
else bad "ctx_fm_set unclosed rc=$rc $out"; fi

# A second worktree holding the same branch makes branch -D fail.
fresh e6 && git -C "$S/repo" worktree add -q -f "$S/wt/e6-other" e6
git -C "$S/repo" update-ref refs/remotes/origin/e6 "$(ref refs/heads/e6)"
out=$("$BIN/ctx-archive" -w demo e6 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -e "$S/wt/e6/.git" ] && ref refs/heads/e6 >/dev/null \
   && ref refs/remotes/origin/e6 >/dev/null \
   && ! grep -q '^ctx-archive: deleted branch e6' <<<"$out" \
   && grep -q 'could not delete branch e6' <<<"$out" \
   && grep -q 'e6-other' <<<"$out"; then
  ok "archive reports branch -D failure with git error and keeps tracking refs"
else bad "archive branch -D failure rc=$rc $out"; fi

# Diverged tracking refs stay intact so their commits remain reachable.
fresh t1 && c1=$(work t1) && git -C "$S/repo" update-ref refs/heads/main "$c1"
echo extra > "$S/wt/t1/extra.txt" && git -C "$S/wt/t1" add extra.txt && git -C "$S/wt/t1" commit -q -m extra
c2=$(git -C "$S/wt/t1" rev-parse HEAD)
git -C "$S/repo" update-ref refs/remotes/origin/t1 "$c2"
git -C "$S/wt/t1" reset -q --hard "$c1"
out=$("$BIN/ctx-archive" -w demo t1 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/t1 >/dev/null && ! ref "$AR/t1" >/dev/null \
   && [ "$(ref refs/remotes/origin/t1)" = "$c2" ] \
   && grep -q "kept tracking ref origin/t1" <<<"$out" \
   && grep -q "$c2" <<<"$out" \
   && grep -q "branch -dr origin/t1" <<<"$out" \
   && ! grep -q '^ctx-archive: deleted tracking ref origin/t1$' <<<"$out"; then
  ok "archive --abandoned keeps a tracking ref ahead of a merged local branch"
else bad "archive diverged tracking abandoned rc=$rc $out"; fi

fresh t2 && c1=$(work t2) && git -C "$S/repo" update-ref refs/heads/main "$c1"
echo extra > "$S/wt/t2/extra.txt" && git -C "$S/wt/t2" add extra.txt && git -C "$S/wt/t2" commit -q -m extra
c2=$(git -C "$S/wt/t2" rev-parse HEAD)
git -C "$S/repo" update-ref refs/remotes/origin/t2 "$c2"
git -C "$S/wt/t2" reset -q --hard "$c1"
out=$("$BIN/ctx-archive" -w demo t2 --merged --no-impact 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/t2 >/dev/null && ! ref "$AR/t2" >/dev/null \
   && [ "$(ref refs/remotes/origin/t2)" = "$c2" ] \
   && grep -q "kept tracking ref origin/t2" <<<"$out"; then
  ok "archive --merged keeps a tracking ref ahead of a merged local branch"
else bad "archive diverged tracking merged rc=$rc $out"; fi

# Tracking refs behind local HEAD or already in main are deleted.
fresh t3 && c1=$(work t3) && git -C "$S/repo" update-ref refs/remotes/origin/t3 "$c1"
echo more > "$S/wt/t3/more.txt" && git -C "$S/wt/t3" add more.txt && git -C "$S/wt/t3" commit -q -m more
c2=$(git -C "$S/wt/t3" rev-parse HEAD) && git -C "$S/repo" update-ref refs/heads/main "$c2"
out=$("$BIN/ctx-archive" -w demo t3 --merged --no-impact 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/t3 >/dev/null && ! ref refs/remotes/origin/t3 >/dev/null \
   && ! ref "$AR/t3" >/dev/null \
   && grep -qxF 'ctx-archive: deleted tracking ref origin/t3' <<<"$out" \
   && ! grep -q 'kept tracking ref' <<<"$out"; then
  ok "archive deletes a tracking ref behind the local tip without extra refs or noise"
else bad "archive behind tracking ref rc=$rc $out"; fi

fresh t4 && base=$(ref refs/heads/t4)
c2=$(work t4) && git -C "$S/repo" update-ref refs/heads/main "$c2"
git -C "$S/repo" update-ref refs/remotes/origin/t4 "$c2"
git -C "$S/wt/t4" reset -q --hard "$base"
out=$("$BIN/ctx-archive" -w demo t4 --merged --no-impact 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/t4 >/dev/null && ! ref refs/remotes/origin/t4 >/dev/null \
   && ! ref "$AR/t4" >/dev/null \
   && grep -qxF 'ctx-archive: deleted tracking ref origin/t4' <<<"$out" \
   && ! grep -q 'kept tracking ref' <<<"$out"; then
  ok "archive deletes a tracking ref ahead of local when main already contains it"
else bad "archive ahead-but-in-main tracking ref rc=$rc $out"; fi

# Across multiple remotes, keep diverged refs even when two remotes share the same commit.
fresh t5 && base=$(ref refs/heads/t5)
remote_tip=$(work t5) && git -C "$S/repo" update-ref refs/remotes/origin/t5 "$remote_tip"
git -C "$S/wt/t5" reset -q --hard "$base"
echo local > "$S/wt/t5/local.txt" && git -C "$S/wt/t5" add local.txt && git -C "$S/wt/t5" commit -q -m local
local_tip=$(git -C "$S/wt/t5" rev-parse HEAD)
git -C "$S/repo" update-ref refs/remotes/fork/t5 "$base"
out=$("$BIN/ctx-archive" -w demo t5 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/t5 >/dev/null \
   && [ "$(ref "$AR/t5")" = "$local_tip" ] \
   && ! ref refs/remotes/fork/t5 >/dev/null \
   && [ "$(ref refs/remotes/origin/t5)" = "$remote_tip" ] \
   && grep -qxF 'ctx-archive: deleted tracking ref fork/t5' <<<"$out" \
   && grep -q 'kept tracking ref origin/t5' <<<"$out"; then
  ok "archive keeps diverged origin tracking ref, deletes ancestor fork ref, and backs up diverged local tip"
else bad "archive multi-remote diverged rc=$rc $out"; fi

fresh t6 && base=$(ref refs/heads/t6)
remote_tip=$(work t6)
git -C "$S/repo" update-ref refs/remotes/origin/t6 "$remote_tip"
git -C "$S/repo" update-ref refs/remotes/upstream/t6 "$remote_tip"
git -C "$S/wt/t6" reset -q --hard "$base"
out=$("$BIN/ctx-archive" -w demo t6 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/t6 >/dev/null \
   && [ "$(ref refs/remotes/origin/t6)" = "$remote_tip" ] \
   && [ "$(ref refs/remotes/upstream/t6)" = "$remote_tip" ] \
   && grep -q 'kept tracking ref origin/t6' <<<"$out" \
   && grep -q 'kept tracking ref upstream/t6' <<<"$out"; then
  ok "archive keeps all tracking refs when multiple remotes share a diverged commit"
else bad "archive multi-remote shared diverged rc=$rc $out"; fi

fresh t7 && git -C "$S/repo" update-ref refs/remotes/origin/sym-target "$(ref refs/heads/main)"
git -C "$S/repo" symbolic-ref refs/remotes/origin/t7 refs/remotes/origin/sym-target
out=$("$BIN/ctx-archive" -w demo t7 --abandoned 2>&1); rc=$?
if [ $rc -eq 0 ] && ! ref refs/heads/t7 >/dev/null \
   && [ "$(git -C "$S/repo" symbolic-ref -q refs/remotes/origin/t7)" = "refs/remotes/origin/sym-target" ] \
   && grep -q 'kept symbolic tracking ref origin/t7' <<<"$out"; then
  ok "archive keeps a symbolic tracking ref"
else bad "archive symbolic tracking ref rc=$rc $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
