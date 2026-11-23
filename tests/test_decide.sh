#!/usr/bin/env bash
# Test ctx-decide validation, ctx-status decision summary, ctx-save warnings, and ctx-promote 05_decision.
#
# Usage  tests/test_decide.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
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
WT="$S/wt/wt-a"
git -C "$S/repo" worktree add -q -b wt-a "$WT" main
(cd "$WT" && "$BIN/ctx-init" >/dev/null 2>&1)
C="$Z_AGENT_CONTEXT/workspaces/repo/wt-a"
H="$C/HANDOFF.md"
T="$C/history/$(date +%F)-today.md"
decide() { (cd "$WT" && "$BIN/ctx-decide" "$@" 2>&1); }
status() { (cd "$WT" && "$BIN/ctx-status" 2>&1); }
has() { grep -qF -- "$1" <<<"$2"; }

# No decisions yet
out=$(decide); rc=$?
if [ $rc -eq 0 ] && has 'Decision log: repo/wt-a' "$out" && has '0 decisions' "$out" && has 'next ID: D1' "$out" \
   && has ': ok' "$out"; then
  ok "no decisions starts at D1 with zero issues"; else bad "no decisions rc=$rc $out"; fi
out=$(decide extra); rc=$?
if [ $rc -ne 0 ] && has 'unknown arguments' "$out"; then
  ok "rejects unknown arguments"; else bad "unknown args rc=$rc $out"; fi

# Legacy entries without ID are only counted
cat > "$C/history/2026-01-02-old.md" <<'EOF'
# 2026-01-02 — Legacy history

## ✓ Decision: Legacy one

- Rationale: a
- Alternatives: b

## ✓ Decision: Legacy two

- Rationale: [broken](no/such.md)

## ✓ Decision (revised): Legacy without direct colon still counts

```markdown
## ✓ Decision: D9 fenced block is not a decision
```
EOF
out=$(decide); rc=$?
if [ $rc -eq 0 ] && has '3 decisions · new format 0 (complete 0) · legacy 3' "$out" && has 'unknown 3' "$out" \
   && has 'next ID: D1' "$out" && has ': ok' "$out"; then
  ok "legacy decisions skip validation, count revised titles, and ignore code fences"; else bad "legacy rc=$rc $out"; fi

# Today's structured entries are validated
cat > "$T" <<'EOF'
# Today — New history

## ✓ Decision: D1 Complete decision

- Decider: user
- Context: test
> user quote
- Rationale: a
- Alternatives: b
- Cost: c

## ✓ Decision: D2 Incomplete decision

- Decider: me
- Rationale:
- Alternatives: b
- Cost:
  - indented line counts as value
EOF
TF="history/$(basename "$T")"
out=$(decide); rc=$?
if [ $rc -eq 1 ] && has "$TF:12 D2 missing Context field" "$out" && has "$TF:12 D2 missing Rationale field" "$out" \
   && has "$TF:12 D2 Decider must be one of" "$out" && ! has ' D2 missing Cost' "$out" && ! has ' D1 ' "$out" \
   && has 'next ID: D3' "$out"; then
  ok "catches missing fields and invalid decider in today's decisions"; else bad "today check rc=$rc $out"; fi
out=$(status); rc=$?
if [ $rc -eq 0 ] && has 'Decision log        : 5 total (new 2, complete 1) · user 1 · superseded 0 · active outside HANDOFF 5 · next ID D3' "$out" \
   && has '⚠ Decision check found 3 issue(s)' "$out"; then
  ok "ctx-status prints decision summary and issue warning"; else bad "ctx-status decisions rc=$rc $out"; fi

# Past structured entries are counted only, and supersedes reduces active count
cat > "$T" <<'EOF'
# Today — New history

## ✓ Decision: D1 Complete decision

- Decider: user
- Context: test
> user quote
- Rationale: a
- Alternatives: b
- Cost: c

## ✓ Decision: D2 Supersedes D1

- Decider: agent proposed, user approved
- Context: test
- Rationale: a
- Alternatives: b
- Cost: c
- Supersedes: D1
EOF
cat > "$C/history/2026-01-03-past.md" <<'EOF'
# 2026-01-03 — Past structured entry

## ✓ Decision: D5 Past incomplete entry is only counted

- Decider: agent
- Context: test

## ★ Impact: Past incomplete impact is skipped by ctx-decide

- Evidence: old commit
EOF
out=$(decide); rc=$?
if [ $rc -eq 0 ] && has '6 decisions · new format 3 (complete 2) · legacy 3' "$out" \
   && has 'deciders: user 1 · agent proposed, user approved 1 · agent 1 · unknown 3' "$out" \
   && has 'superseded 1 · active outside HANDOFF 5' "$out" && has 'next ID: D6' "$out" && has ': ok' "$out"; then
  ok "past incomplete entries are counted only and superseded entries are excluded from active"; else bad "past/supersedes rc=$rc $out"; fi

# Duplicate ID, unknown supersedes target, broken link
cp "$T" "$S/today.good"
cat >> "$T" <<'EOF'

## ✓ Decision: D2 Duplicate ID

- Decider: agent
- Context: test
- Rationale: [table](../05_decision/D2-table.md)
- Alternatives: b
- Cost: c
- Supersedes: D9
EOF
out=$(decide); rc=$?
if [ $rc -eq 1 ] && has ' D2 duplicate ID (2 occurrences)' "$out" && has ' D2 supersedes unknown decision D9' "$out" \
   && has ' D2 broken link ../05_decision/D2-table.md' "$out"; then
  ok "catches duplicate ID, unknown supersedes target, and broken link"; else bad "id/supersedes/link rc=$rc $out"; fi
mkdir -p "$C/05_decision" && echo x > "$C/05_decision/D2-table.md"
out=$(decide)
if has ' D2 duplicate ID (2 occurrences)' "$out" && ! has 'broken link' "$out"; then
  ok "existing 05_decision link passes"; else bad "05_decision link $out"; fi
cp "$S/today.good" "$T"

# HANDOFF validation
python3 - "$H" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("## Confirmed Decisions\n", "## Confirmed Decisions\n\n- Unlinked item\n"
              "- Linked item -> [old](history/2026-01-02-old.md)\n"
              "- Multiline item\n  -> [past](history/2026-01-03-past.md#d5)\n", 1)
s = s.replace("Work has not started yet.",
              "[broken](history/nope.md) [anchor](#x) [web](https://example.com) `[code](no/such.md)` [dir](history)", 1)
open(p, "w").write(s)
PY
nl=$(grep -n '^- Unlinked item$' "$H" | cut -d: -f1)
out=$(decide); rc=$?
if [ $rc -eq 1 ] && has "HANDOFF.md:$nl Confirmed Decisions item has no link" "$out" && has 'broken link history/nope.md' "$out" \
   && [ "$(grep -c 'broken link' <<<"$out")" = 1 ] && [ "$(grep -c 'has no link' <<<"$out")" = 1 ] \
   && has 'active outside HANDOFF 1' "$out"; then
  ok "catches unlinked decision item and broken link in HANDOFF"
else bad "HANDOFF rc=$rc $out"; fi
python3 - "$H" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("- Unlinked item\n", "", 1).replace("[broken](history/nope.md) ", "", 1)
open(p, "w").write(s)
PY
out=$(decide); rc=$?
if [ $rc -eq 0 ] && has ': ok' "$out"; then
  ok "fixed HANDOFF passes with zero issues"; else bad "fixed HANDOFF rc=$rc $out"; fi
out=$(status)
if has 'Decision log        : 6 total (new 3, complete 2) · user 1 · superseded 1 · active outside HANDOFF 1 · next ID D6' "$out" \
   && ! has 'Decision check found' "$out"; then
  ok "ctx-status omits warning when decision check passes"; else bad "ctx-status clean $out"; fi

# Leading D<n> lines match per-decision rather than per-file
cat > "$C/history/2026-01-04-two.md" <<'EOF'
# 2026-01-04 — Two decisions in one file

## ✓ Decision: D6 Linked by D6 line

- Decider: agent
- Context: test
- Rationale: a
- Alternatives: b
- Cost: c

## ✓ Decision: D7 Unlinked sibling decision

- Decider: agent
- Context: test
- Rationale: a
- Alternatives: b
- Cost: c
EOF
python3 - "$H" "$TF" <<'PY'
import sys
p, tf = sys.argv[1:3]
s = open(p).read()
s = s.replace("## Confirmed Decisions\n\n", "## Confirmed Decisions\n\n- D6 Multiline ID item\n  -> [two](history/2026-01-04-two.md)\n"
              "- D2 Today's decision -> [today](%s)\n" % tf, 1)
open(p, "w").write(s)
PY
out=$(decide); rc=$?
if [ $rc -eq 0 ] && has '8 decisions · new format 5' "$out" && has 'active outside HANDOFF 1 (' "$out" && has ': ok' "$out"; then
  ok "D<n> lines match only that decision, not the entire linked file"; else bad "D<n> counting rc=$rc $out"; fi
python3 - "$H" "$TF" <<'PY'
import sys
p, tf = sys.argv[1:3]
s = open(p).read()
s = s.replace("## Confirmed Decisions\n\n", "## Confirmed Decisions\n\n- D9 Missing in history -> [old](history/2026-01-02-old.md)\n"
              "- D1 Superseded -> [today](%s)\n" % tf, 1)
open(p, "w").write(s)
PY
n9=$(grep -n '^- D9 ' "$H" | cut -d: -f1)
n1=$(grep -n '^- D1 ' "$H" | cut -d: -f1)
out=$(decide); rc=$?
if [ $rc -eq 1 ] && has "HANDOFF.md:$n9 decision D9 not found in history" "$out" \
   && has "HANDOFF.md:$n1 decision D1 was superseded (by D2)" "$out" && has 'Check (today' "$out" \
   && [ "$(grep -c '^  HANDOFF.md:' <<<"$out")" = 2 ]; then
  ok "catches HANDOFF D<n> lines referencing missing or superseded decisions"; else bad "D<n> check rc=$rc $out"; fi
python3 - "$H" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s = re.sub(r"(?m)^- D(9|1) [^\n]*\n", "", s)
open(p, "w").write(s)
PY

# Missing ID in today's file is caught only after 2026-11-20
mod() { python3 "$BIN/_ctx_decisions.py" report "$C" "$1" repo/wt-a 2>&1; }
printf '# date — test\n\n## ✓ Decision: Missing ID\n' > "$C/history/2026-11-21-rollout.md"
printf '# date — test\n\n## ✓ Decision: Missing ID\n' > "$C/history/2026-11-20-rollout.md"
out=$(mod 2026-11-21); rc=$?
if [ $rc -eq 1 ] && has 'history/2026-11-21-rollout.md:3 decision heading is missing an ID' "$out" \
   && [ "$(grep -c 'missing an ID' <<<"$out")" = 1 ]; then
  ok "catches missing decision ID after 2026-11-20"; else bad "missing ID rc=$rc $out"; fi
rm "$C/history/2026-11-21-rollout.md"
out=$(mod 2026-11-20); rc=$?
if [ $rc -eq 0 ] && ! has 'missing an ID' "$out" && has ': ok' "$out"; then
  ok "exempts 2026-11-20 rollout day file from missing ID check"; else bad "2026-11-20 file rc=$rc $out"; fi
rm "$C/history/2026-11-20-rollout.md"

# ctx-save commits first and warns without failing
save() { (cd "$WT" && "$BIN/ctx-save" "$@" 2>&1); }
out=$(save "decisions clean"); rc=$?
if [ $rc -eq 0 ] && has 'repo/wt-a: decisions clean' "$out" && ! has 'decision check found' "$out"; then
  ok "ctx-save omits warning when decisions are clean"; else bad "ctx-save clean rc=$rc $out"; fi
cat >> "$T" <<'EOF'

## ✓ Decision: D8 Missing cost

- Decider: agent
- Context: test
- Rationale: a
- Alternatives: b
EOF
out=$(save "decisions warn"); rc=$?
cl=$(grep -n 'ctx-save: .* repo/wt-a: decisions warn$' <<<"$out" | cut -d: -f1)
wl=$(grep -n 'decision check found 1 issue(s)' <<<"$out" | cut -d: -f1)
if [ $rc -eq 0 ] && [ -n "$cl" ] && [ -n "$wl" ] && [ "$cl" -lt "$wl" ] \
   && has "  $TF:" "$out" && has ' D8 missing Cost field' "$out" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" log -1 --format=%s)" = "repo/wt-a: decisions warn" ] \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/wt-a)" ]; then
  ok "ctx-save commits first, prints decision warning, and exits 0"; else bad "ctx-save warn rc=$rc $out"; fi
cp "$S/today.good" "$T"

# Impact lint in today's history (ctx-decide, ctx-save warning, ctx-status)
cat >> "$T" <<'EOF'

## ★ Impact: Valid impact entry

- KR: KR1001, G2, hygiene
- Change: Measured — reduced latency by 20%
- Evidence: PR #10

```markdown
## ★ Impact Fenced heading without colon is ignored

## ★ Impact: Fenced incomplete entry is ignored
```
EOF
out=$(decide); rc=$?
out_sv=$(save "valid impact"); rc_sv=$?
if [ $rc -eq 0 ] && has ': ok' "$out" && [ $rc_sv -eq 0 ] && ! has 'decision check found' "$out_sv"; then
  ok "valid impact entry and fenced examples pass ctx-decide and ctx-save"
else bad "valid impact rc=$rc/$rc_sv dc=[$out] sv=[$out_sv]"; fi

cat >> "$T" <<'EOF'

## ★ Impact Missing colon heading

- KR: hygiene
- Change: Measured — ok
- Evidence: PR #11

## ★ Impact: Broken fields

- KR: hygiene (no matching KR)
- Change: faster startup

## ★ Impact: Missing all fields
EOF
out=$(decide); rc=$?
out_sv=$(save "bad impact"); rc_sv=$?
out_st=$(status); rc_st=$?
if [ $rc -eq 1 ] && has 'impact heading is missing a colon' "$out" \
   && has 'impact invalid KR' "$out" && has 'impact Change must start with Measured or Estimated' "$out" \
   && has 'impact missing Evidence field' "$out" && has 'impact missing KR field' "$out" \
   && has 'impact missing Change field' "$out" \
   && [ $rc_sv -eq 0 ] && has 'decision check found 7 issue(s)' "$out_sv" \
   && [ $rc_st -eq 0 ] && has '⚠ Decision check found 7 issue(s)' "$out_st"; then
  ok "catches colonless impact heading and malformed impact fields in decide, save, and status"
else bad "bad impact rc=$rc/$rc_sv/$rc_st dc=[$out] sv=[$out_sv] st=[$out_st]"; fi
cp "$S/today.good" "$T"

# ctx-promote adds 05_decision
git -C "$S/repo" worktree add -q -b wt-b "$S/wt/wt-b" main
(cd "$S/wt/wt-b" && "$BIN/ctx-init" >/dev/null 2>&1)
out=$(cd "$S/wt/wt-b" && "$BIN/ctx-promote" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -f "$Z_AGENT_CONTEXT/workspaces/repo/wt-b/05_decision/.gitkeep" ] \
   && grep -q 'ctx-save:.*promote to full tier' <<<"$out" \
   && grep -q '/04_plan$' <<<"$out" && grep -q '/05_decision$' <<<"$out"; then
  ok "ctx-promote creates and lists 05_decision"; else bad "ctx-promote rc=$rc $out"; fi

# Failed ctx-save rolls back the promotion so a retry succeeds cleanly.
git -C "$S/repo" worktree add -q -b wt-c "$S/wt/wt-c" main
(cd "$S/wt/wt-c" && "$BIN/ctx-init" >/dev/null 2>&1)
HC="$Z_AGENT_CONTEXT/workspaces/repo/wt-c/HANDOFF.md"
python3 - "$HC" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
open(sys.argv[1], "w").write(re.sub(r"^updated: .*$", "updated: 2000-01-01", s, count=1, flags=re.M))
PY
git -C "$Z_AGENT_CONTEXT" commit -q -am "wt-c old updated"
head -c 6000000 /dev/zero > "$Z_AGENT_CONTEXT/workspaces/repo/wt-c/history/big.bin"
out=$(cd "$S/wt/wt-c" && "$BIN/ctx-promote" 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -qx 'tier: lite' "$HC" && grep -qx 'updated: 2000-01-01' "$HC" \
   && [ ! -d "$Z_AGENT_CONTEXT/workspaces/repo/wt-c/01_research" ] \
   && [ ! -d "$Z_AGENT_CONTEXT/workspaces/repo/wt-c/05_decision" ]; then
  ok "ctx-promote undoes tier, updated, and new dirs when ctx-save fails"
else bad "ctx-promote rollback rc=$rc tier=[$(grep '^tier:' "$HC")] upd=[$(grep '^updated:' "$HC")] $out"; fi
rm -f "$Z_AGENT_CONTEXT/workspaces/repo/wt-c/history/big.bin"
out=$(cd "$S/wt/wt-c" && "$BIN/ctx-promote" 2>&1); rc=$?
if [ $rc -eq 0 ] && git -C "$Z_AGENT_CONTEXT" show HEAD:workspaces/repo/wt-c/HANDOFF.md | grep -qx 'tier: full' \
   && [ -f "$Z_AGENT_CONTEXT/workspaces/repo/wt-c/05_decision/.gitkeep" ] \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/wt-c)" ]; then
  ok "ctx-promote succeeds on retry after fixing save failure"
else bad "ctx-promote retry rc=$rc $out"; fi

# Recover an uncommitted full tier left by an interrupted run, keeping ctx-save warnings visible.
git -C "$S/repo" worktree add -q -b wt-d "$S/wt/wt-d" main
(cd "$S/wt/wt-d" && "$BIN/ctx-init" >/dev/null 2>&1)
HD="$Z_AGENT_CONTEXT/workspaces/repo/wt-d/HANDOFF.md"
python3 - "$HD" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s.replace("tier: lite", "tier: full", 1)
s = s.replace("## Confirmed Decisions\n", "## Confirmed Decisions\n\n- Unlinked promote decision\n", 1)
open(sys.argv[1], "w").write(s)
PY
out=$(cd "$S/wt/wt-d" && "$BIN/ctx-promote" 2>&1); rc=$?
if [ $rc -eq 0 ] && ! grep -q 'already full' <<<"$out" \
   && git -C "$Z_AGENT_CONTEXT" show HEAD:workspaces/repo/wt-d/HANDOFF.md | grep -qx 'tier: full' \
   && [ -f "$Z_AGENT_CONTEXT/workspaces/repo/wt-d/05_decision/.gitkeep" ] \
   && has 'Confirmed Decisions item has no link' "$out" \
   && [ -z "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/wt-d)" ]; then
  ok "ctx-promote finishes an uncommitted tier: full promotion and prints ctx-save warnings"
else bad "ctx-promote partial rc=$rc $out"; fi

# Once committed as full, ctx-promote reports already full without committing unrelated dirty edits.
echo wip >> "$Z_AGENT_CONTEXT/workspaces/repo/wt-d/TODO.md"
before=$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)
out=$(cd "$S/wt/wt-d" && "$BIN/ctx-promote" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qxF 'ctx-promote: already full.' <<<"$out" \
   && [ "$(git -C "$Z_AGENT_CONTEXT" rev-parse HEAD)" = "$before" ] \
   && [ "$(git -C "$Z_AGENT_CONTEXT" status --porcelain -- workspaces/repo/wt-d)" = " M workspaces/repo/wt-d/TODO.md" ]; then
  ok "ctx-promote reports already full without committing unrelated edits"
else bad "ctx-promote already full rc=$rc $out"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- workspaces/repo/wt-d/TODO.md

out=$(cd "$S/wt/wt-d" && "$BIN/ctx-promote" --bogus 2>&1); rc=$?
if [ $rc -ne 0 ]; then
  ok "ctx-promote rejects unknown options"
else bad "ctx-promote unknown opt rc=$rc $out"; fi

# Dir mode supports --topic
N=$S/notes
mkdir -p "$N"
(cd "$N" && "$BIN/ctx-init" --on --topic t >/dev/null 2>&1)
out=$(cd "$N" && "$BIN/ctx-decide" --topic t 2>&1); rc=$?
if [ $rc -eq 0 ] && has 'Decision log: notes/t' "$out" && has 'next ID: D1' "$out"; then
  ok "ctx-decide validates dir-mode topic via --topic"; else bad "dir mode rc=$rc $out"; fi
python3 - "$Z_AGENT_CONTEXT/workspaces/notes/t/HANDOFF.md" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("## Confirmed Decisions\n", "## Confirmed Decisions\n\n- Unlinked topic item\n", 1)
open(p, "w").write(s)
PY
out=$(cd "$N" && "$BIN/ctx-save" --topic t "topic save" 2>&1); rc=$?
if [ $rc -eq 0 ] && has 'notes/t: topic save' "$out" && has 'Confirmed Decisions item has no link' "$out"; then
  ok "dir-mode ctx-save checks that topic's decision log"; else bad "dir mode ctx-save rc=$rc $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
