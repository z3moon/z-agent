#!/usr/bin/env bash
# Test ctx-save --backlog, ctx-backlog (list, take, drop), and their ctx-status and ctx-start parts.
#
# Usage  tests/test_backlog.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
SRC="$(cd "$BIN/.." && pwd -P)"
PROTO="$SRC/rules/attached/agent_context.md"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
export HOME=$S/home
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/no-strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
data_head() { git -C "$Z_AGENT_CONTEXT" rev-parse HEAD; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
last_files() { git -C "$Z_AGENT_CONTEXT" log -1 --name-status --format=; }
item() { printf -- '---\nid: %s\nstatus: open\npriority: P1\ngoal: hygiene\nchecked: 2026-01-01\n---\n# %s\n' "$1" "$2"; }

mkdir -p "$HOME" "$Z_AGENT_CONTEXT/workspaces/repo"
printf '# demo\n' > "$Z_AGENT_CONTEXT/workspaces/repo/AGENTS.md"
printf '{"path": "~/repo", "main_branch": "main"}\n' > "$Z_AGENT_CONTEXT/workspaces/repo/workspace.json"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m seed

git init -q -b main "$HOME/repo" && git -C "$HOME/repo" commit -q --allow-empty -m init
WT="$S/wt/wt-a"
git -C "$HOME/repo" worktree add -q -b wt-a "$WT" main
(cd "$WT" && "$BIN/ctx-init" >/dev/null 2>&1)
R=$Z_AGENT_CONTEXT/workspaces/repo
BL=$R/_backlog
save() { (cd "$WT" && "$BIN/ctx-save" "$@" 2>&1); }

# Add commits only the named item, leaving branch WIP, AGENTS.md, and other items alone.
mkdir -p "$BL"
item B1 one > "$BL/B1-one.md"
item B2 two > "$BL/B2-two.md"
echo wip >> "$R/wt-a/TODO.md"
echo draft >> "$R/AGENTS.md"
out=$(save --backlog B1-one.md "add B1"); rc=$?
st=$(git -C "$Z_AGENT_CONTEXT" status --porcelain)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "repo/backlog: add B1" ] \
   && [ "$(last_files)" = "A	workspaces/repo/_backlog/B1-one.md" ] \
   && grep -qx ' M workspaces/repo/AGENTS.md' <<<"$st" && grep -qx ' M workspaces/repo/wt-a/TODO.md' <<<"$st" \
   && grep -qx '?? workspaces/repo/_backlog/B2-two.md' <<<"$st"; then
  ok "--backlog adds one item without sweeping in branch WIP or AGENTS.md"; else bad "add rc=$rc st=[$st] $out"; fi

# Edit
echo "more" >> "$BL/B1-one.md"
out=$(save --backlog B1-one.md "edit B1"); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "repo/backlog: edit B1" ] \
   && [ "$(last_files)" = "M	workspaces/repo/_backlog/B1-one.md" ]; then
  ok "--backlog commits an edit"; else bad "edit rc=$rc files=[$(last_files)] $out"; fi

# Deleting a tracked item is refused so its number cannot be reused. Other files may still be deleted.
head=$(data_head)
rm "$BL/B1-one.md"
out=$(save --backlog B1-one.md "remove B1"); rc=$?
git -C "$Z_AGENT_CONTEXT" checkout -q HEAD -- workspaces/repo/_backlog/B1-one.md
printf 'x\n' > "$BL/notes.md"
save --backlog notes.md "add notes" >/dev/null
rm "$BL/notes.md"
out2=$(save --backlog notes.md "remove notes"); rc2=$?
if [ $rc -ne 0 ] && grep -q 'refusing to commit the deletion of B1-one.md' <<<"$out" \
   && grep -q 'ctx-backlog drop B1 "<reason>"' <<<"$out" && [ -f "$BL/B1-one.md" ] \
   && [ $rc2 -eq 0 ] && [ "$(last_files)" = "D	workspaces/repo/_backlog/notes.md" ] \
   && [ "$(git -C "$Z_AGENT_CONTEXT" rev-list --count "$head"..HEAD)" = 2 ]; then
  ok "--backlog refuses to delete an item but deletes other files"; else bad "delete rc=$rc rc2=$rc2 files=[$(last_files)] $out | $out2"; fi

# Renaming an item may delete the old name because the new file keeps the number.
mv "$BL/B1-one.md" "$BL/B1-renamed.md"
save --backlog B1-renamed.md "rename B1" >/dev/null
out=$(save --backlog B1-one.md "rename B1"); rc=$?
if [ $rc -eq 0 ] && [ "$(last_files)" = "D	workspaces/repo/_backlog/B1-one.md" ]; then
  ok "--backlog deletes an item name whose number another file keeps"; else bad "rename rc=$rc $out"; fi

# Missing and never-tracked file
head=$(data_head)
out=$(save --backlog B9-none.md "x"); rc=$?
if [ $rc -ne 0 ] && grep -q 'backlog file not found' <<<"$out" && [ "$(data_head)" = "$head" ]; then
  ok "--backlog rejects a missing file"; else bad "missing rc=$rc $out"; fi

# Bad names commit nothing.
good=1
for n in "" ".B2-two.md" "../AGENTS.md" "_backlog/B2-two.md" ".." "B*" "B?-two.md" "B[2]-two.md"; do
  o=$(save --backlog "$n" "x") && { good=0; echo "  accepted [$n]: $o"; }
done
if [ $good -eq 1 ] && [ "$(data_head)" = "$head" ]; then
  ok "--backlog rejects paths, dot names, and glob characters"; else bad "bad names"; fi

# Option conflicts
o1=$(save --backlog B2-two.md --lesson L1.md); r1=$?
o2=$(save --backlog B2-two.md --backlog B2-two.md); r2=$?
o3=$(save --workspace --backlog B2-two.md); r3=$?
if [ $r1 -ne 0 ] && grep -q 'cannot combine --lesson with --backlog' <<<"$o1" \
   && [ $r2 -ne 0 ] && grep -q 'duplicate option: --backlog' <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'cannot combine --backlog with --workspace' <<<"$o3" && [ "$(data_head)" = "$head" ]; then
  ok "--backlog conflicts with other modes"; else bad "conflicts $o1 | $o2 | $o3"; fi

# Dir mode resolves the workspace without a topic and keeps topic WIP out.
N=$HOME/notes
mkdir -p "$N"
(cd "$N" && "$BIN/ctx-init" --on >/dev/null 2>&1)
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m bootstrap
NB=$Z_AGENT_CONTEXT/workspaces/notes/_backlog
mkdir -p "$NB"
item B1 note > "$NB/B1-note.md"
echo wip >> "$Z_AGENT_CONTEXT/workspaces/notes/main/TODO.md"
out=$(cd "$N" && "$BIN/ctx-save" --backlog B1-note.md "add B1" 2>&1); rc=$?
st=$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/notes)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/backlog: add B1" ] \
   && [ "$(last_files)" = "A	workspaces/notes/_backlog/B1-note.md" ] \
   && [ "$st" = " M workspaces/notes/main/TODO.md" ]; then
  ok "--backlog works in dir mode"; else bad "dir mode rc=$rc st=[$st] $out"; fi

# ctx-backlog runs against a second repo so the items above stay out of its counts.
pitem() { printf -- '---\nid: %s\nstatus: %s\npriority: %s\ngoal: hygiene\nchecked: 2026-01-01\n---\n# %s\n' "$1" "$2" "$3" "$4"; }
git init -q -b main "$HOME/repo2" && git -C "$HOME/repo2" commit -q --allow-empty -m init
WT2="$S/wt/wt-b"
git -C "$HOME/repo2" worktree add -q -b wt-b "$WT2" main
(cd "$WT2" && "$BIN/ctx-init" >/dev/null 2>&1)
R2=$Z_AGENT_CONTEXT/workspaces/repo2
BL2=$R2/_backlog
backlog() { (cd "$WT2" && "$BIN/ctx-backlog" "$@" 2>&1); }
renames() { git -C "$Z_AGENT_CONTEXT" log -1 --no-renames --name-status --format=; }

# Empty workspace
out=$(backlog); rc=$?
if [ $rc -eq 0 ] && grep -qx '0 open, 0 hold · next B1' <<<"$out" && grep -q '(no items in ' <<<"$out"; then
  ok "ctx-backlog reports an empty backlog with next B1"; else bad "empty rc=$rc $out"; fi

# Sorting, counts, next ID across _backlog/, context dirs, and _archive/, with a trailing frontmatter comment.
mkdir -p "$BL2" "$R2/_archive/old"
pitem B1 open P2 "low one" > "$BL2/B1-low.md"
printf -- '---\nid: B2\nstatus: open     # open | hold\npriority: P0     # urgent\ngoal: KR1\nrefs: b/123\nchecked: 2026-02-02\n---\n# urgent two\n' > "$BL2/B2-urgent.md"
pitem B3 hold P1 "held three" > "$BL2/B3-held.md"
pitem B7 open P1 "in progress" > "$R2/wt-b/B7-wip.md"
pitem B9 open P1 "archived" > "$R2/_archive/old/B9-done.md"
st0=$(git -C "$Z_AGENT_CONTEXT" status --porcelain); head=$(data_head)
out=$(backlog); rc=$?
order=$(grep -oE 'B[0-9]+ +(open|hold)' <<<"$out" | awk '{print $1}' | tr '\n' ' ')
if [ $rc -eq 0 ] && grep -qx '2 open, 1 hold (P0 1) · next B10' <<<"$out" && [ "$order" = "B2 B3 B1 " ] \
   && grep -q 'B2  *open  *KR1  *2026-02-02  *urgent two' <<<"$out" && grep -q 'B3  *hold ' <<<"$out" \
   && ! grep -q 'in progress\|archived' <<<"$out" && ! grep -q 'Checks' <<<"$out" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" status --porcelain)" = "$st0" ] && [ "$(data_head)" = "$head" ]; then
  ok "ctx-backlog sorts by priority then number and counts every location for the next ID"; else bad "list rc=$rc order=[$order] $out"; fi

# A filled-in copy of the template passes every check.
sed -e 's/^id: B<n>/id: B4/' -e 's/^checked: YYYY-MM-DD/checked: 2026-03-03/' "$BIN/../_template_backlog.md" > "$BL2/B4-tmpl.md"
out=$(backlog); rc=$?
if [ $rc -eq 0 ] && ! grep -q 'Checks' <<<"$out" && grep -q 'B4 .*<One-line summary>' <<<"$out"; then
  ok "a filled-in template copy has no check warnings"; else bad "template rc=$rc $out"; fi
rm "$BL2/B4-tmpl.md"

# Forbidden links are flagged; URLs, bug IDs, anchors, code fences, and HTML comments are not.
cat > "$BL2/B5-links.md" <<'EOF'
---
id: B5
status: open
priority: P1
goal: hygiene
checked: 2026-01-01
---
# links

See [design](../wt-b/03_design/x.md) and [abs](/usr/local/google/home/u/a.md).
Also file:///tmp/x and /home/u/notes.md and /Users/u/n.md and ../history/y.md here.
Fine: https://example.com/home/u/a, b/123456, [sec](#repro), [web](https://example.com/x), <https://e.com>.
```
cd ../ok && cat /home/u/log.txt
```
<!-- relative paths, file://, /home/u are fine in comments -->
EOF
out=$(backlog); rc=$?
n=$(grep -c '_backlog/B5-links.md:[0-9]*: forbidden link' <<<"$out")
if [ $rc -eq 0 ] && [ "$n" -eq 6 ] && grep -q 'B5-links.md:10: forbidden link (relative path): ../wt-b/03_design/x.md' <<<"$out" \
   && grep -q 'B5-links.md:10: forbidden link (machine-local path): /usr/local/google/home/u/a.md' <<<"$out" \
   && grep -q 'B5-links.md:11: forbidden link (file:// link): file:///tmp/x' <<<"$out" \
   && grep -q 'B5-links.md:11: forbidden link (machine-local path): /Users/u/n.md' <<<"$out" \
   && grep -q 'B5-links.md:11: forbidden link (relative path): ../history/y.md' <<<"$out" \
   && grep -q 'Checks (6)' <<<"$out"; then
  ok "ctx-backlog flags forbidden links only outside code fences and comments"; else bad "links rc=$rc n=$n $out"; fi
rm "$BL2/B5-links.md"

# Field, ID, and duplicate checks
printf -- '---\nid: B6\nstatus: wip\npriority: P3\nchecked: 2026-13-01\n---\n' > "$BL2/B6-bad.md"
pitem B8 open P1 "mismatch" > "$BL2/B11-mismatch.md"
pitem X12 open P1 "bad id" > "$BL2/B12-badid.md"
pitem B7 open P2 "dup" > "$BL2/B7-dup.md"
printf 'no frontmatter\n' > "$BL2/B13-nofm.md"
printf 'x\n' > "$BL2/notes.md"
out=$(backlog); rc=$?
if [ $rc -eq 0 ] && grep -q '_backlog/B6-bad.md: invalid status: wip' <<<"$out" \
   && grep -q '_backlog/B6-bad.md: invalid priority: P3' <<<"$out" \
   && grep -q '_backlog/B6-bad.md: invalid checked: 2026-13-01' <<<"$out" \
   && grep -q '_backlog/B6-bad.md: missing goal' <<<"$out" \
   && grep -q '_backlog/B6-bad.md: missing H1 title' <<<"$out" \
   && grep -q '_backlog/B11-mismatch.md: id B8 does not match file name B11' <<<"$out" \
   && grep -q '_backlog/B12-badid.md: invalid id: X12' <<<"$out" \
   && grep -q '_backlog/B13-nofm.md: missing frontmatter' <<<"$out" \
   && grep -q '_backlog/notes.md: not an item file name' <<<"$out" \
   && grep -q 'B7 is used more than once: _backlog/B7-dup.md, wt-b/B7-wip.md' <<<"$out" \
   && grep -qx '.*next B14' <<<"$out"; then
  ok "ctx-backlog flags bad fields, id mismatches, bad names, and duplicate numbers (exit 0)"; else bad "checks rc=$rc $out"; fi
rm "$BL2/B6-bad.md" "$BL2/B11-mismatch.md" "$BL2/B12-badid.md" "$BL2/B7-dup.md" "$BL2/B13-nofm.md" "$BL2/notes.md"

# Usage errors
o1=$(backlog --bogus); r1=$?
o2=$(backlog take); r2=$?
o3=$(backlog take 5); r3=$?
o4=$(backlog take B1 B2); r4=$?
o5=$(backlog --all take B1); r5=$?
o6=$(cd "$N" && "$BIN/ctx-backlog" --all --topic main 2>&1); r6=$?
if [ $r1 -ne 0 ] && grep -q 'unknown argument: --bogus' <<<"$o1" && [ $r2 -ne 0 ] && grep -q 'take requires an item ID' <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'item ID must look like B<n>: 5' <<<"$o3" && [ $r4 -ne 0 ] && grep -q 'unexpected argument: B2' <<<"$o4" \
   && [ $r5 -ne 0 ] && grep -q 'cannot combine --all with take' <<<"$o5" \
   && [ $r6 -ne 0 ] && grep -q 'cannot combine --all with --topic' <<<"$o6"; then
  ok "ctx-backlog rejects bad arguments"; else bad "usage $r1 $o1 | $r2 $o2 | $r3 $o3 | $r4 $o4 | $r5 $o5 | $r6 $o6"; fi

# --all lists every workspace with backlog items from outside any context and skips empty ones.
mkdir -p "$Z_AGENT_CONTEXT/workspaces/empty"
out=$(cd "$S" && "$BIN/ctx-backlog" --all 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q '^--- Backlog (repo2) ---' <<<"$out" && grep -q '^--- Backlog (notes) ---' <<<"$out" \
   && grep -q '^--- Backlog (repo) ---' <<<"$out" && ! grep -q 'empty' <<<"$out" && grep -q 'urgent two' <<<"$out"; then
  ok "ctx-backlog --all covers every workspace without an active context"; else bad "all rc=$rc $out"; fi

# Outside a context the single-workspace form fails clearly.
out=$(cd "$S" && "$BIN/ctx-backlog" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'not a linked worktree' <<<"$out"; then
  ok "ctx-backlog needs a context without --all"; else bad "no ctx rc=$rc $out"; fi

# take moves a tracked item, adds it to TODO.md, fills empty HANDOFF fields, and commits it all at once.
(cd "$WT2" && "$BIN/ctx-save" --backlog B2-urgent.md "add B2" >/dev/null 2>&1)
echo wip >> "$R2/wt-b/TODO.md"
out=$(backlog take B2); rc=$?
files=$(renames | sort)
want=$(printf 'A\tworkspaces/repo2/wt-b/B2-urgent.md\nD\tworkspaces/repo2/_backlog/B2-urgent.md\nM\tworkspaces/repo2/wt-b/HANDOFF.md\nM\tworkspaces/repo2/wt-b/TODO.md\n' | sort)
todo2=$(sed -n '/^## In Progress/,/^## /p' "$R2/wt-b/TODO.md")
if [ $rc -eq 0 ] && [ "$files" = "$want" ] && [ "$(last_msg)" = "repo2/wt-b: take B2" ] \
   && [ -f "$R2/wt-b/B2-urgent.md" ] && [ ! -e "$BL2/B2-urgent.md" ] \
   && grep -qxF -- '- [ ] T1 B2 urgent two → [B2](B2-urgent.md)' <<<"$todo2" \
   && grep -qx 'metrics: \[KR1\]' "$R2/wt-b/HANDOFF.md" && grep -qx 'bug: 123' "$R2/wt-b/HANDOFF.md" \
   && grep -qx -- '- Metrics: KR1' "$R2/wt-b/HANDOFF.md" \
   && grep -q 'TODO.md: added T1' <<<"$out" && grep -q 'HANDOFF.md: metrics: \[KR1\]' <<<"$out" \
   && grep -q 'HANDOFF.md: bug: 123' <<<"$out" \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo2/wt-b/TODO.md workspaces/repo2/wt-b/HANDOFF.md)" ]; then
  ok "take moves a tracked item and commits it with the TODO.md and HANDOFF.md fills"; else bad "take rc=$rc files=[$files] todo=[$todo2] $out"; fi

# take of a never-committed item commits only the destination and TODO.md, leaving filled fields alone.
out=$(backlog take B3); rc=$?
want=$(printf 'A\tworkspaces/repo2/wt-b/B3-held.md\nM\tworkspaces/repo2/wt-b/TODO.md\n')
if [ $rc -eq 0 ] && [ "$(renames | sort)" = "$want" ] && [ ! -e "$BL2/B3-held.md" ] \
   && grep -qF -- '- [ ] T2 B3 held three → [B3](B3-held.md)' "$R2/wt-b/TODO.md" \
   && grep -qx 'metrics: \[KR1\]' "$R2/wt-b/HANDOFF.md" && ! grep -q 'HANDOFF.md:' <<<"$out"; then
  ok "take handles an untracked item and keeps filled HANDOFF fields"; else bad "take untracked rc=$rc files=[$(renames)] $out"; fi

# Unknown ID, ID already taken, and name collision change nothing.
pitem B1 open P2 "low one" > "$R2/wt-b/B1-low.md"
head=$(data_head)
o1=$(backlog take B99); r1=$?
o2=$(backlog take B7); r2=$?
o3=$(backlog take B1); r3=$?
if [ $r1 -ne 0 ] && grep -q 'B99 not found' <<<"$o1" \
   && [ $r2 -ne 0 ] && grep -q 'B7 is not in _backlog/ (found at wt-b/B7-wip.md)' <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'already exists' <<<"$o3" && [ -f "$BL2/B1-low.md" ] && [ "$(data_head)" = "$head" ]; then
  ok "take rejects unknown, already-taken, and colliding items"; else bad "take errors $r1 $o1 | $r2 $o2 | $r3 $o3"; fi
rm "$R2/wt-b/B1-low.md"

# Dir mode lists without a topic and takes into the resolved topic.
out=$(cd "$N" && "$BIN/ctx-backlog" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'B1  *open .*note' <<<"$out"; then
  ok "ctx-backlog lists in dir mode without a topic"; else bad "dir list rc=$rc $out"; fi
out=$(cd "$N" && "$BIN/ctx-backlog" --topic main take B1 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/main: take B1" ] && [ -f "$Z_AGENT_CONTEXT/workspaces/notes/main/B1-note.md" ] \
   && grep -qx 'metrics: \[hygiene\]' "$Z_AGENT_CONTEXT/workspaces/notes/main/HANDOFF.md"; then
  ok "take works in dir mode"; else bad "dir take rc=$rc $out"; fi

# take numbers after the highest T, drops rp: IDs, keeps a set bug:, and notes a TODO.md without In Progress.
WT4="$S/wt/wt-d"
git -C "$HOME/repo2" worktree add -q -b wt-d "$WT4" main
(cd "$WT4" && "$BIN/ctx-init" >/dev/null 2>&1)
D4=$R2/wt-d
printf '# TODO\n\n## In Progress\n\n- [ ] T3 a\n\n## Done\n\n- [x] T7 b\n' > "$D4/TODO.md"
sed 's/^bug:.*/bug: 999/' "$D4/HANDOFF.md" > "$S/h4" && cat "$S/h4" > "$D4/HANDOFF.md"
printf -- '---\nid: B15\nstatus: open\npriority: P1\ngoal: KR5, rp:R3\nrefs: [b/77, b/88]\nchecked: 2026-01-01\n---\n# fifteen\n' > "$BL2/B15-fifteen.md"
pitem B16 open P1 "sixteen" > "$BL2/B16-sixteen.md"
out=$(cd "$WT4" && "$BIN/ctx-backlog" take B15 2>&1); rc=$?
want=$(printf '# TODO\n\n## In Progress\n\n- [ ] T3 a\n- [ ] T8 B15 fifteen → [B15](B15-fifteen.md)\n\n## Done\n\n- [x] T7 b')
if [ $rc -eq 0 ] && [ "$(cat "$D4/TODO.md")" = "$want" ] && grep -qx 'metrics: \[KR5\]' "$D4/HANDOFF.md" \
   && grep -qx 'bug: 999' "$D4/HANDOFF.md" && ! grep -q 'bug:' <<<"$out"; then
  ok "take numbers TODO items, drops rp: IDs from metrics, and keeps a set bug"; else bad "take fill rc=$rc todo=[$(cat "$D4/TODO.md")] $out"; fi
printf '# TODO\n\n- [ ] T1 x\n' > "$D4/TODO.md"
out=$(cd "$WT4" && "$BIN/ctx-backlog" take B16 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'TODO.md: no In Progress section, so add B16 by hand' <<<"$out" \
   && [ "$(cat "$D4/TODO.md")" = "$(printf '# TODO\n\n- [ ] T1 x')" ] && grep -qx 'metrics: \[KR5\]' "$D4/HANDOFF.md"; then
  ok "take leaves a TODO.md without In Progress alone and says so"; else bad "take no section rc=$rc $out"; fi
rm "$D4/TODO.md"
awk '/^metrics:/ { print "metrics:"; print "  - KR9"; next } { print }' "$D4/HANDOFF.md" > "$S/h4" && cat "$S/h4" > "$D4/HANDOFF.md"
pitem B17 open P1 "seventeen" > "$BL2/B17-seventeen.md"
out=$(cd "$WT4" && "$BIN/ctx-backlog" take B17 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'TODO.md: not found, so add B17 by hand' <<<"$out" && ! grep -q 'metrics' <<<"$out" \
   && [ "$(sed -n '/^metrics:/,+1p' "$D4/HANDOFF.md")" = "$(printf 'metrics:\n  - KR9')" ]; then
  ok "take treats block-list metrics as set and reports a missing TODO.md"; else bad "take block metrics rc=$rc $out"; fi
"$BIN/ctx-archive" -w repo2 wt-d --abandoned >/dev/null 2>&1

# ctx-status summarizes the backlog and lists this context's items by number.
pitem B10 open P0 "tenth" > "$R2/wt-b/B10-tenth.md"
out=$(cd "$WT2" && "$BIN/ctx-status" 2>&1); rc=$?
items=$(sed -n "/^This context's items: /,/^[^ T]/p" <<<"$out" | sed -e "s/^This context's items: //" -e 's/^ *//' | grep '^B')
want=$(printf 'B2 urgent two\nB3 held three\nB7 in progress\nB10 tenth')
if [ $rc -eq 0 ] && grep -qx 'Workspace backlog   : 1 open, 0 hold' <<<"$out" && [ "$items" = "$want" ] \
   && ! grep -q 'Backlog checks' <<<"$out" && ! grep -q 'low one' <<<"$out"; then
  ok "ctx-status prints backlog counts and this context's items"; else bad "status rc=$rc items=[$items] $out"; fi

# Check problems become one warning that points to ctx-backlog.
printf -- '---\nid: B11\n---\n# bad\n' > "$BL2/B11-bad.md"
out=$(cd "$WT2" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qx '  ⚠ Backlog checks found 4 issue(s). Run ctx-backlog for details.' <<<"$out" \
   && ! grep -q 'missing status' <<<"$out"; then
  ok "ctx-status reports a backlog check count without listing warnings"; else bad "status warn rc=$rc $out"; fi
rm "$BL2/B11-bad.md"

# An unreadable item leaves ctx-status running.
chmod 000 "$BL2/B1-low.md"
out=$(cd "$WT2" && "$BIN/ctx-status" 2>&1); rc=$?
chmod 644 "$BL2/B1-low.md"
if [ $rc -eq 0 ] && grep -qx 'Workspace backlog   : ? (run ctx-backlog to check)' <<<"$out" \
   && grep -q '^--- Branches in this workspace ---' <<<"$out"; then
  ok "ctx-status survives a backlog read error"; else bad "status error rc=$rc $out"; fi

# Dir mode with a topic shows an empty backlog and the topic's item.
out=$(cd "$N" && "$BIN/ctx-status" --topic main 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qx 'Workspace backlog   : 0 open, 0 hold' <<<"$out" \
   && grep -qx "This context's items: B1 note" <<<"$out"; then
  ok "ctx-status shows backlog summary and topic items in dir mode"; else bad "dir status rc=$rc $out"; fi

# ctx-start lists this context's item files right after HANDOFF.
out=$(cd "$WT2" && "$BIN/ctx-start" --session s-b 2>/dev/null); rc=$?
L=$R2/wt-b
reads=$(sed -n '/^--- Files to read/,/^$/p' <<<"$out" | grep '^[0-9]')
want=$(printf '1. %s/HANDOFF.md (%s\n2. %s/B2-urgent.md (backlog item taken by this context)\n3. %s/B3-held.md (backlog item taken by this context)\n4. %s/B7-wip.md (backlog item taken by this context)\n5. %s/B10-tenth.md (backlog item taken by this context)\n6. %s (agent-context protocol, applies for the rest of the session; skip if already read in this session)' \
  "$L" "$(wc -l <"$R2/wt-b/HANDOFF.md" | tr -d ' ') lines). Read this first" "$L" "$L" "$L" "$L" "$PROTO")
nb=$(sed -n 's/^--- ctx-start output \([0-9]*\) bytes.*/\1/p' <<<"$out")
if [ $rc -eq 0 ] && [ "$reads" = "$want" ] && [ "$nb" = "$(printf '%s\n' "$out" | wc -c | tr -d ' ')" ]; then
  ok "ctx-start lists item files after HANDOFF and the protocol last within the output budget"; else bad "start rc=$rc reads=[$reads] want=[$want]"; fi

out=$(cd "$N" && "$BIN/ctx-start" --session s-n --topic main 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && grep -qxF "2. $Z_AGENT_CONTEXT/workspaces/notes/main/B1-note.md (backlog item taken by this context)" <<<"$out"; then
  ok "ctx-start lists topic item files in dir mode"; else bad "dir start rc=$rc $out"; fi
out=$(cd "$WT" && "$BIN/ctx-start" --session s-a 2>/dev/null); rc=$?
if [ $rc -eq 0 ] && ! grep -q 'backlog item' <<<"$out"; then
  ok "ctx-start lists no item files when the context has none"; else bad "start none rc=$rc $out"; fi

# A BOM and CRLF line endings parse like a plain file.
printf '\357\273\277---\r\nid: B20\r\nstatus: hold\r\npriority: P0\r\ngoal: hygiene\r\nchecked: 2026-11-24\r\n---\r\n# bom crlf\r\n\r\nsee ../x.md\r\n' > "$BL2/B20-bom.md"
out=$(backlog); rc=$?
if [ $rc -eq 0 ] && grep -q 'P0  *B20  *hold  *hygiene  *2026-11-24  *bom crlf$' <<<"$out" \
   && grep -qx '  _backlog/B20-bom.md:10: forbidden link (relative path): ../x.md' <<<"$out" \
   && ! grep -q 'B20-bom.md: ' <<<"$out" && ! grep -q $'\r' <<<"$out"; then
  ok "ctx-backlog reads items with a BOM and CRLF line endings"; else bad "bom rc=$rc $out"; fi
rm "$BL2/B20-bom.md"

# A number reused only in _archive/ is a duplicate, but archived content is not checked.
mkdir -p "$R2/_archive/gone"
pitem B21 open P1 "live" > "$BL2/B21-live.md"
printf -- '---\nid: B21\n---\nSee ../wt-b/HANDOFF.md\n' > "$R2/_archive/gone/B21-old.md"
out=$(backlog); rc=$?
if [ $rc -eq 0 ] && grep -qx '  B21 is used more than once: _archive/gone/B21-old.md, _backlog/B21-live.md' <<<"$out" \
   && ! grep -q '_archive/gone/B21-old.md:' <<<"$out" && grep -q 'next B22$' <<<"$out"; then
  ok "ctx-backlog flags a number reused in _archive/ without checking archived content"; else bad "archive dup rc=$rc $out"; fi
rm -r "$R2/_archive/gone" "$BL2/B21-live.md"

# --all shows a workspace whose only finding is a warning on a taken item.
mkdir -p "$Z_AGENT_CONTEXT/workspaces/wonly/t1"
printf -- '---\nid: B1\nstatus: open\npriority: P1\ngoal: hygiene\nchecked: 2026-01-01\n---\nno heading\n' > "$Z_AGENT_CONTEXT/workspaces/wonly/t1/B1-x.md"
out=$(cd "$S" && "$BIN/ctx-backlog" --all 2>&1); rc=$?
blk=$(sed -n '/^--- Backlog (wonly) ---/,/^--- Backlog (/p' <<<"$out")
if [ $rc -eq 0 ] && grep -qx '0 open, 0 hold · next B2' <<<"$blk" \
   && grep -qx '  t1/B1-x.md: missing H1 title' <<<"$blk" && ! grep -q '(no items in' <<<"$blk"; then
  ok "ctx-backlog --all lists a workspace that only has warnings"; else bad "all warn-only rc=$rc $out"; fi
rm -r "$Z_AGENT_CONTEXT/workspaces/wonly"

# ctx-status shows a placeholder for a taken item without an H1.
printf -- '---\nid: B23\nstatus: open\npriority: P1\ngoal: hygiene\nchecked: 2026-01-01\n---\nno heading\n' > "$R2/wt-b/B23-notitle.md"
out=$(cd "$WT2" && "$BIN/ctx-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qx ' \{22\}B23 (no title)' <<<"$out"; then
  ok "ctx-status shows (no title) for a taken item without an H1"; else bad "status no title rc=$rc $out"; fi
rm "$R2/wt-b/B23-notitle.md"

# Archiving a context moves its items along. Their numbers still count and their links stop being checked.
WT3="$S/wt/wt-c"
git -C "$HOME/repo2" worktree add -q -b wt-c "$WT3" main
(cd "$WT3" && "$BIN/ctx-init" >/dev/null 2>&1)
printf -- '---\nid: B30\nstatus: open\npriority: P1\ngoal: hygiene\nchecked: 2026-01-01\n---\n# derived\n\nSee [h](history/x.md) and file:///tmp/x.md\n' > "$BL2/B30-derived.md"
(cd "$WT3" && "$BIN/ctx-save" --backlog B30-derived.md "add B30" >/dev/null 2>&1)
(cd "$WT3" && "$BIN/ctx-backlog" take B30 >/dev/null 2>&1)
before=$(backlog)
out=$("$BIN/ctx-archive" -w repo2 wt-c --abandoned 2>&1); rc=$?
after=$(backlog); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ -f "$R2/_archive/wt-c/B30-derived.md" ] && [ ! -e "$R2/wt-c" ] \
   && [ "$(grep -c 'wt-c/B30-derived.md:[0-9]*: forbidden link' <<<"$before")" -eq 2 ] \
   && ! grep -q 'B30-derived' <<<"$after" && grep -q 'next B31$' <<<"$after"; then
  ok "archived items keep their number and leave content checks"; else bad "archive rc=$rc rc2=$rc2 $out | $before | $after"; fi

# Dropping the highest number moves it to _archive/_dropped/ with the reason, so the number is not reused.
pitem B31 open P1 "highest" > "$BL2/B31-highest.md"
(cd "$WT2" && "$BIN/ctx-save" --backlog B31-highest.md "add B31" >/dev/null 2>&1)
out=$(backlog drop B31 "superseded by B1"); rc=$?
files=$(renames | sort)
want=$(printf 'A\tworkspaces/repo2/_archive/_dropped/B31-highest.md\nD\tworkspaces/repo2/_backlog/B31-highest.md\n')
after=$(backlog)
if [ $rc -eq 0 ] && [ "$files" = "$want" ] && [ "$(last_msg)" = "repo2/backlog: drop B31" ] \
   && [ ! -e "$BL2/B31-highest.md" ] && grep -q 'Its number stays reserved' <<<"$out" \
   && [ "$(tail -3 "$R2/_archive/_dropped/B31-highest.md")" = "$(printf '## Dropped\n\n%s: superseded by B1' "$(date +%Y-%m-%d)")" ] \
   && grep -q 'next B32$' <<<"$after" && ! grep -q 'highest\|Checks' <<<"$after"; then
  ok "drop keeps the highest number reserved and records the reason"; else bad "drop rc=$rc files=[$files] $out | $after"; fi

# drop needs a reason and an item in _backlog/, and never overwrites an earlier drop.
pitem B1 open P2 "low one again" > "$R2/_archive/_dropped/B1-low.md"
head=$(data_head)
o1=$(backlog drop B1); r1=$?
o2=$(backlog drop B1 "  "); r2=$?
o3=$(backlog drop B99 x); r3=$?
o4=$(backlog drop B7 x); r4=$?
o5=$(backlog drop B1 x); r5=$?
o6=$(backlog --all drop B1 x); r6=$?
if [ $r1 -ne 0 ] && grep -q 'drop requires an item ID and a reason' <<<"$o1" \
   && [ $r2 -ne 0 ] && grep -q 'drop requires a non-empty reason' <<<"$o2" \
   && [ $r3 -ne 0 ] && grep -q 'B99 not found' <<<"$o3" \
   && [ $r4 -ne 0 ] && grep -q 'B7 is not in _backlog/ (found at wt-b/B7-wip.md)' <<<"$o4" \
   && [ $r5 -ne 0 ] && grep -q 'already exists' <<<"$o5" && [ -f "$BL2/B1-low.md" ] \
   && [ $r6 -ne 0 ] && grep -q 'cannot combine --all with drop' <<<"$o6" && [ "$(data_head)" = "$head" ]; then
  ok "drop rejects a missing reason, unknown or taken items, and collisions"; else bad "drop errors $o1 | $o2 | $o3 | $o4 | $o5 | $o6"; fi
rm "$R2/_archive/_dropped/B1-low.md"

# A failed commit restores the item to _backlog/ unchanged.
cp "$BL2/B1-low.md" "$S/b1.orig"
mkdir -p "$S/failgit"
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = commit ] && exit 1; done\nexec "%s" "$@"\n' "$(command -v git)" > "$S/failgit/git"
chmod +x "$S/failgit/git"
out=$( (cd "$WT2" && PATH="$S/failgit:$PATH" "$BIN/ctx-backlog" drop B1 x) 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'restored to _backlog/ unchanged' <<<"$out" && cmp -s "$BL2/B1-low.md" "$S/b1.orig" \
   && [ ! -e "$R2/_archive/_dropped/B1-low.md" ] && git -C "$Z_AGENT_CONTEXT" diff --cached --quiet; then
  ok "drop restores the item when the commit fails"; else bad "drop rollback rc=$rc $out"; fi

# A failed take commit restores the item, TODO.md, and HANDOFF.md, unsaved edits included.
echo wip2 >> "$R2/wt-b/TODO.md"
sed 's/^metrics:.*/metrics: []/; s/^bug:.*/bug: /' "$R2/wt-b/HANDOFF.md" > "$S/h2" && cat "$S/h2" > "$R2/wt-b/HANDOFF.md"
cp "$R2/wt-b/TODO.md" "$S/todo.orig"; cp "$R2/wt-b/HANDOFF.md" "$S/handoff.orig"
out=$( (cd "$WT2" && PATH="$S/failgit:$PATH" "$BIN/ctx-backlog" take B1) 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'TODO.md and HANDOFF.md were restored' <<<"$out" && cmp -s "$BL2/B1-low.md" "$S/b1.orig" \
   && [ ! -e "$R2/wt-b/B1-low.md" ] && cmp -s "$R2/wt-b/TODO.md" "$S/todo.orig" \
   && cmp -s "$R2/wt-b/HANDOFF.md" "$S/handoff.orig" && git -C "$Z_AGENT_CONTEXT" diff --cached --quiet; then
  ok "take restores the item, TODO.md, and HANDOFF.md when the commit fails"; else bad "take rollback rc=$rc $out"; fi
(cd "$WT2" && "$BIN/ctx-save" "wip" >/dev/null 2>&1)

# Dir mode drops without a topic, and an untracked item commits only the destination.
pitem B2 open P1 "note two" > "$NB/B2-two.md"
out=$(cd "$N" && "$BIN/ctx-backlog" drop B2 "not needed" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/backlog: drop B2" ] \
   && [ "$(renames)" = "$(printf 'A\tworkspaces/notes/_archive/_dropped/B2-two.md')" ] && [ ! -e "$NB/B2-two.md" ]; then
  ok "drop works in dir mode and with an untracked item"; else bad "dir drop rc=$rc files=[$(renames)] $out"; fi

# Main checkout with an existing workspace resolves workspace-level backlog commands without creating a link.
M2="$HOME/repo2"
mkdir -p "$M2/sub"
out_root=$(cd "$M2" && "$BIN/ctx-backlog" 2>&1); rc_root=$?
out_sub=$(cd "$M2/sub" && "$BIN/ctx-backlog" 2>&1); rc_sub=$?
if [ $rc_root -eq 0 ] && [ $rc_sub -eq 0 ] && grep -q '^--- Backlog (repo2) ---' <<<"$out_root" \
   && grep -q 'B1  *open .*low one' <<<"$out_root" && grep -q '^--- Backlog (repo2) ---' <<<"$out_sub" \
   && [ ! -e "$M2/.agent-context" ] && [ ! -L "$M2/.agent-context" ]; then
  ok "main checkout and its subdir list backlog when workspace.json exists"; else bad "main list rc=$rc_root/$rc_sub $out_root | $out_sub"; fi

pitem B32 open P1 "from main" > "$BL2/B32-main.md"
out_save=$(cd "$M2" && "$BIN/ctx-save" --backlog B32-main.md "add B32 from main" 2>&1); rc_save=$?
save_files=$(git -C "$Z_AGENT_CONTEXT" log -1 --name-status --format=)
out_drop=$(cd "$M2" && "$BIN/ctx-backlog" drop B32 "dropped from main" 2>&1); rc_drop=$?
drop_files=$(renames | sort)
want_drop=$(printf 'A\tworkspaces/repo2/_archive/_dropped/B32-main.md\nD\tworkspaces/repo2/_backlog/B32-main.md\n')
if [ $rc_save -eq 0 ] && [ "$save_files" = "A	workspaces/repo2/_backlog/B32-main.md" ] \
   && [ $rc_drop -eq 0 ] && [ "$drop_files" = "$want_drop" ] && [ "$(last_msg)" = "repo2/backlog: drop B32" ] \
   && [ ! -e "$M2/.agent-context" ] && [ ! -L "$M2/.agent-context" ]; then
  ok "main checkout saves and drops backlog items"; else bad "main save/drop rc=$rc_save/$rc_drop $out_save | $out_drop"; fi

out_take=$(cd "$M2" && "$BIN/ctx-backlog" take B1 2>&1); rc_take=$?
out_topic=$(cd "$M2" && "$BIN/ctx-backlog" --topic main 2>&1); rc_topic=$?
out_ws_save=$(cd "$M2" && "$BIN/ctx-save" --workspace "no" 2>&1); rc_ws_save=$?
out_start=$(cd "$M2" && "$BIN/ctx-start" 2>&1); rc_start=$?
if [ $rc_take -ne 0 ] && grep -q 'not a linked worktree' <<<"$out_take" \
   && [ $rc_topic -ne 0 ] && grep -q 'not a linked worktree' <<<"$out_topic" \
   && [ $rc_ws_save -ne 0 ] && grep -q 'not a linked worktree' <<<"$out_ws_save" \
   && [ $rc_start -eq 0 ] && grep -q '^ctx-start: skip (not a linked worktree)' <<<"$out_start" \
   && [ -f "$BL2/B1-low.md" ] && [ ! -e "$M2/.agent-context" ] && [ ! -L "$M2/.agent-context" ]; then
  ok "main checkout still rejects take, --topic, and ctx-save --workspace, and ctx-start still skips"; else bad "main invariants rc=$rc_take/$rc_topic/$rc_ws_save/$rc_start $out_take | $out_topic | $out_ws_save | $out_start"; fi

# Boundary conditions for main-checkout workspace resolution.
NOWS="$HOME/no-ws-repo"
git init -q -b main "$NOWS" && git -C "$NOWS" commit -q --allow-empty -m init
out_nows=$(cd "$NOWS" && "$BIN/ctx-backlog" 2>&1); rc_nows=$?
if [ $rc_nows -ne 0 ] && grep -q 'no workspace found for repository' <<<"$out_nows" \
   && [ ! -e "$Z_AGENT_CONTEXT/workspaces/no-ws-repo" ] && [ ! -e "$NOWS/.agent-context" ] && [ ! -L "$NOWS/.agent-context" ]; then
  ok "git repo without workspace.json fails without creating a workspace"; else bad "no-ws rc=$rc_nows $out_nows"; fi

mkdir -p "$S/wrong-target"
python3 "$BIN/_ctx_links.py" set "$M2" dir repo2 "$S/wrong-target"
out_badlink=$(cd "$M2" && "$BIN/ctx-backlog" 2>&1); rc_badlink=$?
python3 "$BIN/_ctx_links.py" set "$M2" dir repo2 "$S/no-such-target"
out_dangle=$(cd "$M2" && "$BIN/ctx-backlog" 2>&1); rc_dangle=$?
python3 "$BIN/_ctx_links.py" remove "$M2" dir >/dev/null
if [ $rc_badlink -ne 0 ] && grep -q 'does not point to this directory' <<<"$out_badlink" \
   && [ $rc_dangle -ne 0 ] && grep -q 'does not point to this directory' <<<"$out_dangle"; then
  ok "mismatched or dangling binding on main checkout is not bypassed"; else bad "badlink rc=$rc_badlink/$rc_dangle $out_badlink | $out_dangle"; fi

BARE="$HOME/bare-repo.git"
git init -q --bare "$BARE"
out_bare=$(cd "$BARE" && "$BIN/ctx-backlog" 2>&1); rc_bare=$?
out_gitdir=$(cd "$M2/.git" && "$BIN/ctx-backlog" 2>&1); rc_gitdir=$?
if [ $rc_bare -ne 0 ] && grep -qE 'git directory without a working tree|not a linked worktree' <<<"$out_bare" \
   && [ $rc_gitdir -ne 0 ] && grep -q 'git directory without a working tree' <<<"$out_gitdir"; then
  ok "bare repo and .git directory stay rejected"; else bad "bare/gitdir rc=$rc_bare/$rc_gitdir $out_bare | $out_gitdir"; fi

COL_A="$HOME/col-a-b"
COL_B="$HOME/col-a/b"
git init -q -b main "$COL_A" && git -C "$COL_A" commit -q --allow-empty -m init
git init -q -b main "$COL_B" && git -C "$COL_B" commit -q --allow-empty -m init
mkdir -p "$Z_AGENT_CONTEXT/workspaces/col-a-b/_backlog"
printf '{"path": "~/col-a-b", "main_branch": "main"}\n' > "$Z_AGENT_CONTEXT/workspaces/col-a-b/workspace.json"
pitem B1 open P1 "owner only" > "$Z_AGENT_CONTEXT/workspaces/col-a-b/_backlog/B1-owner.md"
out_cola=$(cd "$COL_A" && "$BIN/ctx-backlog" 2>&1); rc_cola=$?
out_colb=$(cd "$COL_B" && "$BIN/ctx-backlog" 2>&1); rc_colb=$?
if [ $rc_cola -eq 0 ] && grep -q 'owner only' <<<"$out_cola" \
   && [ $rc_colb -ne 0 ] && grep -q 'no workspace found for repository' <<<"$out_colb" && ! grep -q 'owner only' <<<"$out_colb"; then
  ok "workspace name collision does not leak another repository's workspace"; else bad "collision rc=$rc_cola/$rc_colb $out_cola | $out_colb"; fi

NESTED="$M2/nested-repo"
git init -q -b main "$NESTED" && git -C "$NESTED" commit -q --allow-empty -m init
out_nested=$(cd "$NESTED" && "$BIN/ctx-backlog" 2>&1); rc_nested=$?
rm -rf "$NESTED"
if [ $rc_nested -ne 0 ] && grep -q 'no workspace found for repository' <<<"$out_nested"; then
  ok "nested git repo does not resolve parent repo workspace"; else bad "nested rc=$rc_nested $out_nested"; fi

SUBSRC="$S/subsrc"
git init -q -b main "$SUBSRC" && git -C "$SUBSRC" commit -q --allow-empty -m init
git -C "$M2" -c protocol.file.allow=always submodule add -q "$SUBSRC" submod
out_submod=$(cd "$M2/submod" && "$BIN/ctx-backlog" 2>&1); rc_submod=$?
if [ $rc_submod -ne 0 ] && grep -q 'no workspace found for repository' <<<"$out_submod"; then
  ok "git submodule does not resolve superproject workspace"; else bad "submod rc=$rc_submod $out_submod"; fi

mkdir -p "$N/sub"
out_nsub=$(cd "$N/sub" && "$BIN/ctx-backlog" 2>&1); rc_nsub=$?
(cd "$N" && "$BIN/ctx-init" --off >/dev/null 2>&1)
out_noff=$(cd "$N" && "$BIN/ctx-backlog" 2>&1); rc_noff=$?
if [ $rc_nsub -ne 0 ] && grep -q 'not a linked worktree' <<<"$out_nsub" \
   && [ $rc_noff -ne 0 ] && grep -q 'not a linked worktree' <<<"$out_noff"; then
  ok "non-git subdir and disabled non-git dir stay rejected"; else bad "non-git rc=$rc_nsub/$rc_noff $out_nsub | $out_noff"; fi

every=$(awk '/^## Every Session$/{on=1;next} on&&/^## /{exit} on' "$SRC/rules/agent_context.md")
missing=""
for tok in '~/.config/z-agent/.code/bin/' '`ctx-backlog`' '`ctx-backlog --all`' '`ctx-lessons`' '`ctx-workspace`' \
           '`ctx-save --backlog' '`ctx-backlog drop' '`ctx-save --lesson'; do
  grep -qF -- "$tok" <<<"$every" || missing="${missing:+$missing, }$tok"
done
if [ -z "$missing" ]; then
  ok "core rule documents workspace-level backlog and lessons commands under Every Session"
else
  bad "core rule missing under Every Session: $missing"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
