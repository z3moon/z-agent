#!/usr/bin/env bash
# Test standalone strategy layer: str-status, ctx-setup --strategy, active_layers, promo_file, and z-str-* skills,
# plus the STRATEGY.md reader (_ctx_strategy.py) shared with ctx-status and ctx-impact.
#
# Usage  tests/test_strategy.sh
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
BIN="${BIN:-$SRC/bin}"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
export HOME=$S/home
export XDG_CONFIG_HOME=$S/home/.config
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID Z_AGENT_CONTEXT Z_AGENT_STRATEGY Z_AGENT_CONFIG
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

mkdir -p "$HOME"

# 1. str-status works in a plain directory without any strategy configured
out=$(cd "$S" && Z_AGENT_CONTEXT=$S/no-ctx Z_AGENT_STRATEGY=$S/no-strat "$BIN/str-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'not configured' <<<"$out"; then
  ok "str-status handles missing strategy cleanly in plain directory"
else
  bad "str-status missing rc=$rc $out"
fi

# 2. str-status guides user to /z-str-init when strategy repo is linked but uninitialized
mkdir -p "$S/empty-strat"
out=$(cd "$S" && Z_AGENT_CONTEXT=$S/no-ctx Z_AGENT_STRATEGY=$S/empty-strat "$BIN/str-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'not initialized' <<<"$out" && grep -q '/z-str-init' <<<"$out"; then
  ok "str-status prints /z-str-init hint for empty strategy repo"
else
  bad "str-status empty rc=$rc $out"
fi

# 3. str-status parses active_layers, Focus, Deadlines, Non-Goals, and principles.local.md
STRAT=$S/strat
mkdir -p "$STRAT/okr" "$STRAT/promo"
cat > "$STRAT/STRATEGY.md" <<'MD'
---
as_of: 2026-11-22
review_by: 2020-01-01
active_layers: [okr, promo, deadlines, non_goals]
okr_file: okr/2026-q4.md
promo_file: promo/custom-rubric.md
---

# STRATEGY

## Focus This Quarter

1. G1 Ship v1 release

## Deadlines & Gates

- 2020-01-02 — Feature freeze

## Non-Goals

- Rewrite legacy build tool
MD
cat > "$STRAT/okr/2026-q4.md" <<'MD'
# 2026 Q4
- G1 Ship v1 release
MD
cat > "$STRAT/promo/custom-rubric.md" <<'MD'
| ID | Criterion | Scope | Delta |
|---|---|---|---|
| rp:A1 | Lead design | team | Δ |
| rp:A2 | Write tests | team | - |
MD
echo "# Local overrides" > "$STRAT/principles.local.md"

CTX=$S/ctx
mkdir -p "$CTX/workspaces"
out=$(cd "$S" && Z_AGENT_CONTEXT=$CTX Z_AGENT_STRATEGY=$STRAT "$BIN/str-status" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'G1 Ship v1 release' <<<"$out" \
   && grep -q 'overdue' <<<"$out" \
   && grep -q 'Rewrite legacy build tool' <<<"$out" \
   && grep -q 'review_by.*has passed' <<<"$out" \
   && grep -q 'principles.local.md' <<<"$out" \
   && grep -q '1 role-profile delta item' <<<"$out"; then
  ok "str-status prints focus, overdue deadlines, non-goals, local principles, and rubric gaps"
else
  bad "str-status populated rc=$rc $out"
fi

# 4. ctx-impact --gaps uses promo_file from STRATEGY.md frontmatter
out=$(cd "$S" && Z_AGENT_CONTEXT=$CTX Z_AGENT_STRATEGY=$STRAT "$BIN/ctx-impact" --gaps 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'rp:A1' <<<"$out" && ! grep -q 'rp:A2' <<<"$out"; then
  ok "ctx-impact --gaps resolves promo_file from STRATEGY.md frontmatter"
else
  bad "ctx-impact --gaps promo_file rc=$rc $out"
fi

# 5. ctx-impact --gaps falls back to *checklist*.md without level hardcoding
STRAT2=$S/strat2
mkdir -p "$STRAT2/promo"
cat > "$STRAT2/promo/staff-checklist.md" <<'MD'
| ID | Criterion | Scope | Delta |
|---|---|---|---|
| rp:S1 | Cross-org arch | org | Δ |
MD
out=$(cd "$S" && Z_AGENT_CONTEXT=$CTX Z_AGENT_STRATEGY=$STRAT2 "$BIN/ctx-impact" --gaps 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q 'rp:S1' <<<"$out"; then
  ok "ctx-impact --gaps finds *checklist*.md fallback cleanly"
else
  bad "ctx-impact --gaps fallback rc=$rc $out"
fi

# 6. ctx-setup --strategy creates and git-inits a missing strategy repo and prints /z-str-init hint
CLONE=$S/clone
cp -r "$SRC/bin" "$SRC/rules" "$SRC/skills" "$SRC/_template_strategy" "$SRC/.githooks" "$CLONE/" 2>/dev/null || {
  mkdir -p "$CLONE"
  cp -r "$SRC/bin" "$SRC/rules" "$SRC/skills" "$SRC/_template_strategy" "$SRC/.githooks" "$CLONE/"
}
git config --global user.name "Test User"
git config --global user.email "test@example.com"
out=$("$CLONE/bin/ctx-setup" --context "$S/new-ctx" --strategy "$S/new-strat" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -d "$S/new-strat/.git" ] && [ -L "$CLONE/.strategy" ] \
   && [ -d "$S/new-ctx/.git" ] && [ -L "$CLONE/.context" ] \
   && grep -q '/z-str-init' <<<"$out"; then
  ok "ctx-setup --context and --strategy create git repos, link .context/.strategy, and hint /z-str-init"
else
  bad "ctx-setup --strategy rc=$rc $out"
fi

# 6b. ctx-setup --strategy rejects a plain non-git strategy folder with git init guidance, then accepts it after git init
CLONE2=$S/clone2
mkdir -p "$CLONE2"
cp -r "$SRC/bin" "$SRC/rules" "$SRC/skills" "$SRC/_template_strategy" "$SRC/.githooks" "$CLONE2/"
ln -s "$S/new-ctx" "$CLONE2/.context"
PLAIN=$S/plain-strat
mkdir -p "$PLAIN"
printf -- '---\nas_of: 2026-01-01\nreview_by: 9999-12-31\n---\n\n## Focus This Quarter\n\n- KR9 plain folder\n' > "$PLAIN/STRATEGY.md"
out=$("$CLONE2/bin/ctx-setup" --strategy "$PLAIN" 2>&1); rc=$?
PLAIN_OTHER=$S/plain-other
mkdir -p "$PLAIN_OTHER" && echo notes > "$PLAIN_OTHER/notes.txt"
out_o=$("$CLONE2/bin/ctx-setup" --strategy "$PLAIN_OTHER" 2>&1); rc_o=$?
if [ $rc -ne 0 ] && [ ! -L "$CLONE2/.strategy" ] && [ ! -e "$PLAIN/.git" ] \
   && grep -qF "git -C \"$PLAIN\" init" <<<"$out" \
   && [ $rc_o -ne 0 ] && grep -q 'STRATEGY.md' <<<"$out_o" && [ ! -e "$PLAIN_OTHER/.git" ]; then
  git -C "$PLAIN" init -q
  out2=$("$CLONE2/bin/ctx-setup" --strategy "$PLAIN" 2>&1); rc2=$?
  if [ $rc2 -eq 0 ] && [ "$(readlink "$CLONE2/.strategy")" = "$PLAIN" ] \
     && grep -q 'strategy layer active' <<<"$out2"; then
    ok "ctx-setup --strategy suggests git init for plain strategy folder and links after init"
  else
    bad "ctx-setup --strategy after git init rc=$rc2 $out2"
  fi
else
  bad "ctx-setup --strategy plain folder rc=$rc/$rc_o $out ---- $out_o"
fi

# 7. All 5 z-str-* skills exist, and only write skills disable model invocation
for s in z-str-init z-str-update z-str-next z-str-review z-str-check; do
  [ -f "$SRC/skills/$s/SKILL.md" ] || bad "missing skill $s"
done
if grep -q 'disable-model-invocation: true' "$SRC/skills/z-str-init/SKILL.md" \
   && grep -q 'disable-model-invocation: true' "$SRC/skills/z-str-update/SKILL.md" \
   && [ -f "$SRC/skills/z-str-init/agents/openai.yaml" ] \
   && [ -f "$SRC/skills/z-str-update/agents/openai.yaml" ] \
   && ! grep -q 'disable-model-invocation' "$SRC/skills/z-str-check/SKILL.md" \
   && ! grep -q 'disable-model-invocation' "$SRC/skills/z-str-next/SKILL.md" \
   && ! grep -q 'disable-model-invocation' "$SRC/skills/z-str-review/SKILL.md"; then
  ok "z-str-* skills enforce write-gate on init/update and keep read skills model-invocable"
else
  bad "z-str-* skill invocation flags mismatch"
fi

# 8-15. STRATEGY.md frontmatter and layer edge cases (audit E9), shared by str-status, ctx-status, and ctx-impact
has() { grep -qF -- "$1" <<<"$2"; }
sst() { (cd "$S" && Z_AGENT_CONTEXT=${2:-$S/no-ctx} Z_AGENT_STRATEGY=$1 "$BIN/str-status" 2>&1); }
mkstrat() { mkdir -p "$1" && cat > "$1/STRATEGY.md"; }

# 8. An empty active_layers list turns every layer off (E9a)
mkstrat "$S/e9a" <<'MD'
---
as_of: 2026-11-01
review_by: 2099-01-05
active_layers: []
---
## Focus This Quarter
1. F-a
## Deadlines & Gates
- 2020-11-30 — gate-a
## Non-Goals
- NG-a
MD
out=$(sst "$S/e9a" "$CTX"); rc=$?
if [ $rc -eq 0 ] && has 'F-a' "$out" && has 'layers: none' "$out" && ! has 'gate-a' "$out" \
   && ! has 'NG-a' "$out" && ! has 'role-profile' "$out" && ! has '⚠' "$out"; then
  ok "str-status treats active_layers: [] as every layer off"
else
  bad "str-status [] rc=$rc $out"
fi

# 9. Double-quoted, single-quoted, and bare values with trailing comments read the same (E9b, custom promo_file)
qstrat() {
  printf -- '---\nas_of: %s2026-11-01%s\nreview_by: %s%s%s  # next review\nokr_file: %sokr/2026-q4.md%s # current\npromo_file: %spromo/rubric.md%s\nactive_layers: [okr, promo]\n---\n## Focus This Quarter\n1. F-q\n' \
    "$2" "$2" "$2" "$3" "$2" "$2" "$2" "$2" "$2" > "$1/STRATEGY.md"
}
n=0
for q in '"' "'" ''; do
  n=$((n+1)); D=$S/q$n
  mkdir -p "$D/okr" "$D/promo"
  printf -- '- KR1 x\n' > "$D/okr/2026-q4.md"
  printf -- '| ID | Criterion | Scope | Delta |\n|---|---|---|---|\n| rp:Q%s | Lead | team | Δ |\n' "$n" > "$D/promo/rubric.md"
  qstrat "$D" "$q" 2099-12-31
  out=$(sst "$D" "$CTX"); rc=$?
  gaps=$(cd "$S" && Z_AGENT_CONTEXT=$CTX Z_AGENT_STRATEGY=$D "$BIN/ctx-impact" --gaps 2>&1); rc2=$?
  qstrat "$D" "$q" 2020-01-01
  old=$(sst "$D")
  if [ $rc -eq 0 ] && has 'as_of 2026-11-01 · review_by 2099-12-31 · layers: okr, promo' "$out" \
     && ! has '⚠' "$out" && has '1 role-profile delta item' "$out" \
     && [ $rc2 -eq 0 ] && has "rp:Q$n" "$gaps" && has 'review_by (2020-01-01) has passed' "$old"; then
    ok "str-status and ctx-impact --gaps read ${q:-bare} values with trailing comments"
  else
    bad "quote style [$q] rc=$rc/$rc2 out=$out gaps=$gaps old=$old"
  fi
done

# 10. CRLF line endings (E9c)
mkdir -p "$S/e9c"
printf -- '---\r\nas_of: 2026-11-01\r\nreview_by: 2020-01-01\r\nactive_layers: [okr]\r\n---\r\n## Focus This Quarter\r\n1. F-c\r\n## Non-Goals\r\n- NG-c\r\n' > "$S/e9c/STRATEGY.md"
out=$(sst "$S/e9c"); rc=$?
if [ $rc -eq 0 ] && has 'F-c' "$out" && has 'layers: okr' "$out" \
   && has 'review_by (2020-01-01) has passed' "$out" && ! has 'NG-c' "$out"; then
  ok "str-status reads CRLF frontmatter"
else
  bad "str-status CRLF rc=$rc $out"
fi

# 11. A UTF-8 BOM, uppercase keys, and mixed-case layer names
mkdir -p "$S/e9u"
printf '\357\273\277---\nReview_By: 2020-01-01\nACTIVE_LAYERS: [OKR, Deadlines]\n---\n## focus this quarter\n1. F-u\n## Deadlines & Gates\n- 2020-01-02 — gate-u\n## Non-Goals\n- NG-u\n' > "$S/e9u/STRATEGY.md"
out=$(sst "$S/e9u"); rc=$?
if [ $rc -eq 0 ] && has 'F-u' "$out" && has 'layers: okr, deadlines' "$out" && has 'gate-u  ⚠ overdue' "$out" \
   && has 'review_by (2020-01-01) has passed' "$out" && ! has 'NG-u' "$out"; then
  ok "str-status reads frontmatter after a BOM with uppercase keys and layer names"
else
  bad "str-status BOM/case rc=$rc $out"
fi

# 12. Listed layers without their section warn; missing promo_file (E9d)
mkstrat "$S/e9d" <<'MD'
---
as_of: 2026-11-06
review_by: 2099-01-05
active_layers: [okr, promo, deadlines, non_goals]
okr_file: okr/q.md
promo_file: promo/missing.md
---
# STRATEGY
## Goal
x
## Focus This Quarter
1. F-d
## KPI Hierarchy
- KPI due 2026-11-25
MD
mkdir -p "$S/e9d/okr" && : > "$S/e9d/okr/q.md"
out=$(sst "$S/e9d"); rc=$?
if [ $rc -eq 0 ] && has 'F-d' "$out" \
   && has 'Active layers without a section: deadlines (## Deadlines & Gates), non_goals (## Non-Goals)' "$out" \
   && has 'Missing referenced files: promo_file (promo/missing.md)' "$out" && ! has 'okr_file (' "$out"; then
  ok "str-status warns about active layers without a section"
else
  bad "str-status missing sections rc=$rc $out"
fi

# 13. More than 60 lines warns, exactly 60 does not (E9e). Without active_layers, missing sections stay quiet.
mkdir -p "$S/e9e"
{ printf -- '---\nas_of: 2026-11-01\nreview_by: 2099-01-05\n---\n## Focus This Quarter\n'
  i=0; while [ $i -lt 55 ]; do i=$((i+1)); echo "$i. item"; done; } > "$S/e9e/STRATEGY.md"
out60=$(sst "$S/e9e"); rc=$?
echo "56. item" >> "$S/e9e/STRATEGY.md"
out61=$(sst "$S/e9e")
if [ $rc -eq 0 ] && ! has '⚠' "$out60" && has 'STRATEGY.md has 61 lines (limit 60)' "$out61"; then
  ok "str-status warns when STRATEGY.md exceeds 60 lines"
else
  bad "str-status line limit rc=$rc out60=$out60 out61=$out61"
fi

# 14. Block list active_layers with a quoted, commented item (E9f)
mkstrat "$S/e9f" <<'MD'
---
as_of: 2026-11-01
review_by: 2099-01-05
active_layers:
  - okr
  - "deadlines"  # gates only
okr_file: okr/q.md
---
## Focus This Quarter
1. F-f
## Deadlines & Gates
- 2099-01-01 — gate-f
## Non-Goals
- NG-f
MD
mkdir -p "$S/e9f/okr" && : > "$S/e9f/okr/q.md"
out=$(sst "$S/e9f"); rc=$?
if [ $rc -eq 0 ] && has 'layers: okr, deadlines' "$out" && has 'gate-f' "$out" && ! has 'NG-f' "$out" \
   && ! has '⚠' "$out"; then
  ok "str-status reads block list active_layers"
else
  bad "str-status block list rc=$rc $out"
fi

# 15. ctx-status shares the reader for quoted review_by and okr_file, ## Focus, and an empty active_layers
CTX2=$S/ctx2
git init -q -b main "$CTX2" && git -C "$CTX2" commit -q --allow-empty -m seed
git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init
WT=$S/wt/wt-s
git -C "$S/repo" worktree add -q -b wt-s "$WT" main
(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/no-strat "$BIN/ctx-init" >/dev/null 2>&1)
WT_H="$(python3 "$BIN/_ctx_links.py" get "$WT" worktree)/HANDOFF.md"
python3 - "$WT_H" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
open(p, "w").write(s.replace("metrics: []", "metrics: [KR9]", 1))
PY
D=$S/cs
mkdir -p "$D/okr" "$D/goals"
printf -- '- KR1 other\n' > "$D/okr/2026-q4.md"
printf -- '- KR9 target\n' > "$D/goals/q.md"
cst() {
  printf -- '---\nreview_by: %s\nokr_file: %s\nactive_layers: %s\n---\n## Focus\n1. F-s\n' "$1" "$2" "$3" > "$D/STRATEGY.md"
  (cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$D "$BIN/ctx-status" 2>&1)
}
out=$(cst '"2099-12-31"' '"goals/q.md"' '["okr"]'); rc=$?
old=$(cst "'2020-01-01'" missing.md '[okr]')
off=$(cst 2099-12-31 missing.md '[]')
if [ $rc -eq 0 ] && has 'review_by 2099-12-31' "$out" && has '  1. F-s' "$out" \
   && ! has 'review_by has passed' "$out" && ! has 'IDs not found' "$out" \
   && has 'review_by has passed' "$old" && has 'IDs not found in OKR files: KR9' "$old" \
   && ! has 'IDs not found' "$off"; then
  ok "ctx-status reads quoted review_by and okr_file, ## Focus, and active_layers: []"
else
  bad "ctx-status strategy rc=$rc out=$out old=$old off=$off"
fi

# 16. str-status deadline proximity thresholds (overdue, due in 0d..14d, 15d quiet, invalid date ignored)
mkdir -p "$S/deadlines"
python3 - "$S/deadlines/STRATEGY.md" <<'PY'
import datetime, sys
today = datetime.date.today()
d = lambda n: (today + datetime.timedelta(days=n)).isoformat()
text = "\n".join([
    "---",
    "as_of: 2026-01-01",
    "review_by: 2099-12-31",
    "active_layers: [deadlines]",
    "---",
    "## Deadlines & Gates",
    "- %s — yesterday-gate" % d(-1),
    "- %s — today-gate" % d(0),
    "- %s — week-gate" % d(7),
    "- %s — edge14-gate" % d(14),
    "- %s — far15-gate" % d(15),
    "- 2026-02-30 — bogus-date-gate",
    "",
])
open(sys.argv[1], "w").write(text)
PY
out=$(sst "$S/deadlines"); rc=$?
far_line=$(grep 'far15-gate' <<<"$out" || true)
bogus_line=$(grep 'bogus-date-gate' <<<"$out" || true)
if [ $rc -eq 0 ] && has 'yesterday-gate  ⚠ overdue (1d)' "$out" \
   && has 'today-gate  ⚠ due in 0d' "$out" && has 'week-gate  ⚠ due in 7d' "$out" \
   && has 'edge14-gate  ⚠ due in 14d' "$out" \
   && [ -n "$far_line" ] && ! has '⚠' "$far_line" \
   && [ -n "$bogus_line" ] && ! has '⚠' "$bogus_line"; then
  ok "str-status flags overdue and due-in-0d..14d deadlines while keeping 15d and invalid dates quiet"
else
  bad "str-status deadlines rc=$rc $out"
fi

# 17. str-status warns on malformed or impossible review_by dates without claiming they passed
mkstrat "$S/badrev1" <<'MD'
---
as_of: 2026-01-01
review_by: 2026-02-30
active_layers: []
---
## Focus This Quarter
1. F-r1
MD
mkstrat "$S/badrev2" <<'MD'
---
as_of: 2026-01-01
review_by: Q4-2026
active_layers: []
---
## Focus This Quarter
1. F-r2
MD
out1=$(sst "$S/badrev1"); rc1=$?
out2=$(sst "$S/badrev2"); rc2=$?
if [ $rc1 -eq 0 ] && has 'review_by (2026-02-30) is not a valid YYYY-MM-DD date' "$out1" && ! has 'has passed' "$out1" \
   && [ $rc2 -eq 0 ] && has 'review_by (Q4-2026) is not a valid YYYY-MM-DD date' "$out2" && ! has 'has passed' "$out2"; then
  ok "str-status warns on malformed or impossible review_by dates"
else
  bad "str-status bad review_by rc=$rc1/$rc2 out1=$out1 out2=$out2"
fi

# 18. str-status filters deadlines/promo when only non_goals is active and gates missing-file warnings by layer
mkdir -p "$S/lay/promo"
cat > "$S/lay/promo/checklist.md" <<'MD'
| ID | Criterion | Scope | Delta |
|---|---|---|---|
| rp:L1 | Hidden when promo off | team | Δ |
MD
mkstrat "$S/lay" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [non_goals]
okr_file: okr/missing.md
promo_file: promo/missing.md
---
## Deadlines & Gates
- 2020-01-02 — hidden-gate
## Non-Goals
- Visible non-goal
MD
out_ng=$(sst "$S/lay" "$CTX"); rc_ng=$?
mkstrat "$S/lay" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [okr]
okr_file: okr/missing.md
promo_file: promo/missing.md
---
## Focus This Quarter
1. F-okr
MD
out_okr=$(sst "$S/lay" "$CTX"); rc_okr=$?
if [ $rc_ng -eq 0 ] && has 'Visible non-goal' "$out_ng" && ! has 'hidden-gate' "$out_ng" \
   && ! has 'role-profile' "$out_ng" && ! has 'Missing referenced files' "$out_ng" \
   && [ $rc_okr -eq 0 ] && has 'Missing referenced files: okr_file (okr/missing.md)' "$out_okr" \
   && ! has 'promo_file (' "$out_okr" && ! has 'role-profile' "$out_okr"; then
  ok "str-status filters inactive layers and gates missing-file warnings by active_layers"
else
  bad "str-status layer filter rc=$rc_ng/$rc_okr ng=$out_ng okr=$out_okr"
fi

# 19. str-status prints core principles fallback, custom override, and principles.local.md
CODE_DIR="$(cd "$BIN/.." && pwd -P)"
mkstrat "$S/prin" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: []
---
## Focus This Quarter
1. F-p
MD
out_core=$(sst "$S/prin"); rc_core=$?
echo "# Local" > "$S/prin/principles.local.md"
out_loc=$(sst "$S/prin"); rc_loc=$?
echo "# Custom" > "$S/prin/principles.md"
out_cust=$(sst "$S/prin"); rc_cust=$?
if [ $rc_core -eq 0 ] && has "principles: $CODE_DIR/_template_strategy/principles.md" "$out_core" \
   && ! has 'principles.local.md' "$out_core" \
   && [ $rc_loc -eq 0 ] && has "principles: $CODE_DIR/_template_strategy/principles.md, $S/prin/principles.local.md" "$out_loc" \
   && [ $rc_cust -eq 0 ] && has "principles: $S/prin/principles.md, $S/prin/principles.local.md" "$out_cust" \
   && ! has '_template_strategy/principles.md' "$out_cust"; then
  ok "str-status prefers custom principles.md over core template and appends principles.local.md"
else
  bad "str-status principles rc=$rc_core/$rc_loc/$rc_cust core=$out_core loc=$out_loc cust=$out_cust"
fi

# 20. ctx-status recognizes G/O/KPI/KR IDs, flags only unknown IDs, and exempts hygiene
set_metrics() {
  python3 - "$WT_H" "$1" <<'PY'
import re, sys
p, val = sys.argv[1:3]
s = open(p).read()
open(p, "w").write(re.sub(r"^metrics:.*$", "metrics: " + val, s, count=1, flags=re.M))
PY
}
mkdir -p "$S/cs-ids/okr"
printf -- '---\nas_of: 2026-01-01\nreview_by: 2099-12-31\nactive_layers: [okr]\n---\n## Focus This Quarter\n1. F-id\n' > "$S/cs-ids/STRATEGY.md"
printf -- '- KR10 first\n- O42 obj\n- G1 goal\n- KPI7 metric\n' > "$S/cs-ids/okr/2026-q4.md"
set_metrics '[G1, O42, KPI7, KR10]'
out_ok=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/cs-ids "$BIN/ctx-status" 2>&1); rc_ok=$?
set_metrics '[G1, G99, KPI8]'
out_unk=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/cs-ids "$BIN/ctx-status" 2>&1); rc_unk=$?
set_metrics '[hygiene]'
out_hyg=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/cs-ids "$BIN/ctx-status" 2>&1); rc_hyg=$?
if [ $rc_ok -eq 0 ] && ! has 'IDs not found' "$out_ok" && ! has 'metrics is empty' "$out_ok" \
   && [ $rc_unk -eq 0 ] && has 'IDs not found in OKR files: G99, KPI8' "$out_unk" \
   && [ $rc_hyg -eq 0 ] && ! has 'IDs not found' "$out_hyg" && ! has 'metrics is empty' "$out_hyg"; then
  ok "ctx-status recognizes G/O/KPI/KR IDs, reports unknown IDs, and exempts hygiene"
else
  bad "ctx-status IDs rc=$rc_ok/$rc_unk/$rc_hyg ok=$out_ok unk=$out_unk hyg=$out_hyg"
fi

# 21. ctx-status suppresses unknown-ID warnings when no OKR files exist and suppresses all OKR warnings when okr layer is off
mkstrat "$S/cs-nookr" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [okr]
---
## Focus This Quarter
1. F-no
MD
set_metrics '[KR999]'
out_nofile=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/cs-nookr "$BIN/ctx-status" 2>&1); rc_nofile=$?
set_metrics '[]'
out_nofile_empty=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/cs-nookr "$BIN/ctx-status" 2>&1); rc_nofile_empty=$?

mkdir -p "$S/cs-okroff/okr"
printf -- '- KR1 real\n' > "$S/cs-okroff/okr/2026-q4.md"
mkstrat "$S/cs-okroff" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [deadlines]
---
## Deadlines & Gates
- 2099-01-01 — gate
MD
set_metrics '[]'
out_off_empty=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/cs-okroff "$BIN/ctx-status" 2>&1); rc_off_empty=$?
set_metrics '[KR999]'
out_off_unk=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/cs-okroff "$BIN/ctx-status" 2>&1); rc_off_unk=$?
if [ $rc_nofile -eq 0 ] && ! has 'IDs not found' "$out_nofile" \
   && [ $rc_nofile_empty -eq 0 ] && has 'metrics is empty' "$out_nofile_empty" \
   && [ $rc_off_empty -eq 0 ] && ! has 'metrics is empty' "$out_off_empty" \
   && [ $rc_off_unk -eq 0 ] && ! has 'IDs not found' "$out_off_unk"; then
  ok "ctx-status suppresses unknown-ID warnings without OKR files and skips metric warnings when okr layer is off"
else
  bad "ctx-status okr suppression rc=$rc_nofile/$rc_nofile_empty/$rc_off_empty/$rc_off_unk"
fi

# 22. ctx-impact --gaps falls back when promo_file is missing and exits non-zero when no checklist exists
FB=$S/gaps-fb
mkdir -p "$FB/promo"
mkstrat "$FB" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [promo]
promo_file: promo/does-not-exist.md
---
MD
printf '| ID | Criterion | Scope | Delta |\n|---|---|---|---|\n| rp:FB1 | Generic fallback | team | Δ |\n' > "$FB/promo/checklist.md"
printf '| ID | Criterion | Scope | Delta |\n|---|---|---|---|\n| rp:FB2 | Glob fallback | team | Δ |\n' > "$FB/promo/staff-checklist.md"
out_fb1=$(cd "$S" && Z_AGENT_CONTEXT=$CTX Z_AGENT_STRATEGY=$FB "$BIN/ctx-impact" --gaps 2>&1); rc_fb1=$?
rm "$FB/promo/checklist.md"
out_fb2=$(cd "$S" && Z_AGENT_CONTEXT=$CTX Z_AGENT_STRATEGY=$FB "$BIN/ctx-impact" --gaps 2>&1); rc_fb2=$?
rm "$FB/promo/staff-checklist.md"
out_fb3=$(cd "$S" && Z_AGENT_CONTEXT=$CTX Z_AGENT_STRATEGY=$FB "$BIN/ctx-impact" --gaps 2>&1); rc_fb3=$?
if [ $rc_fb1 -eq 0 ] && has 'rp:FB1' "$out_fb1" && ! has 'rp:FB2' "$out_fb1" \
   && [ $rc_fb2 -eq 0 ] && has 'rp:FB2' "$out_fb2" \
   && [ $rc_fb3 -ne 0 ] && has 'ctx-impact: checklist not found:' "$out_fb3"; then
  ok "ctx-impact --gaps falls back from missing promo_file to checklist.md, *checklist*.md, then errors"
else
  bad "ctx-impact --gaps fallback rc=$rc_fb1/$rc_fb2/$rc_fb3 fb1=$out_fb1 fb2=$out_fb2 fb3=$out_fb3"
fi

# 23. ctx-impact --gaps ignores delta in the description column and honors --since/--until
COL_CTX=$S/col-ctx
COL_STRAT=$S/col-strat
mkdir -p "$COL_CTX/workspaces/ws1/b1/history" "$COL_STRAT/promo"
cat > "$COL_STRAT/promo/checklist.md" <<'MD'
| ID | Criterion | Scope | Delta |
|---|---|---|---|
| rp:DESC | Reduce Δ latency | team | - |
| rp:COL3 | Scope delta | Δ | - |
| rp:COL4 | Ship arch | team | Δ |
| rp:WIN | Windowed item | team | Δ |
MD
cat > "$COL_CTX/workspaces/ws1/b1/history/2026-01-10-win.md" <<'MD'
# 2026-01-10 — Early evidence

## ★ Impact: Landed early work

- KR: KR1
- Change: Measured — shipped
- Evidence: PR #1
- rp: rp:WIN
MD
out_all=$(cd "$S" && Z_AGENT_CONTEXT=$COL_CTX Z_AGENT_STRATEGY=$COL_STRAT "$BIN/ctx-impact" --gaps 2>&1); rc_all=$?
out_feb=$(cd "$S" && Z_AGENT_CONTEXT=$COL_CTX Z_AGENT_STRATEGY=$COL_STRAT "$BIN/ctx-impact" --gaps --since 2026-02-01 2>&1); rc_feb=$?
if [ $rc_all -eq 0 ] && has 'rp:COL3' "$out_all" && has 'rp:COL4' "$out_all" \
   && ! has 'rp:DESC' "$out_all" && ! has 'rp:WIN' "$out_all" \
   && [ $rc_feb -eq 0 ] && has 'rp:WIN' "$out_feb" && ! has 'rp:DESC' "$out_feb"; then
  ok "ctx-impact --gaps ignores delta in description column and respects date filters"
else
  bad "ctx-impact --gaps desc/window rc=$rc_all/$rc_feb all=$out_all feb=$out_feb"
fi

# 24. ctx-impact --by rp|branch|kr, Date override filtering, multi-workspace + _archive, and unlinked strategy
MCTX=$S/mctx
mkdir -p "$MCTX/workspaces/ws-a/feat-1/history" \
         "$MCTX/workspaces/ws-a/_archive/feat-2/history" \
         "$MCTX/workspaces/ws-b/feat-3/history"
printf -- '---\nstatus: merged\n---\n' > "$MCTX/workspaces/ws-a/_archive/feat-2/HANDOFF.md"
cat > "$MCTX/workspaces/ws-a/feat-1/history/2026-04-01-backfill.md" <<'MD'
# 2026-04-01 — Backfilled entry

## ★ Impact: Cut cold start time

- KR: KR10, G2
- Change: Measured — 30% faster
- Evidence: PR #10
- rp: rp:R1, rp:R2
- Date: 2026-02-15
MD
cat > "$MCTX/workspaces/ws-a/_archive/feat-2/history/2026-02-20-clean.md" <<'MD'
# 2026-02-20 — Merged archive entry

## ★ Impact: Fix stale lock cleanup

- KR: hygiene
- Change: Measured — zero leaks
- Evidence: PR #20
MD
cat > "$MCTX/workspaces/ws-b/feat-3/history/2026-03-05-opt.md" <<'MD'
# 2026-03-05 — Second workspace entry

## ★ Impact: Trim bundle size

- KR: G2
- Change: Estimated — 10% smaller
- Evidence: design doc
- rp: rp:R1
MD
mimp() { (cd "$S" && Z_AGENT_CONTEXT=$MCTX Z_AGENT_STRATEGY=$S/no-strat "$BIN/ctx-impact" "$@" 2>&1); }
out_rp=$(mimp --by rp); rc_rp=$?
out_br=$(mimp --by branch); rc_br=$?
out_win=$(mimp --by kr --since 2026-02-15 --until 2026-02-20); rc_win=$?
out_mar=$(mimp --since 2026-03-01); rc_mar=$?
out_nogap=$(mimp --gaps); rc_nogap=$?
if [ $rc_rp -eq 0 ] && has '★ Impact 3 (measured 2 · estimated 1) · start ~ 9999 · by rp' "$out_rp" \
   && has '[rp:R1] 2' "$out_rp" && has '[rp:R2] 1' "$out_rp" && has '[(untagged)] 1' "$out_rp" \
   && [ $rc_br -eq 0 ] && has 'by branch' "$out_br" \
   && has '[ws-a/feat-1] 1' "$out_br" && has '[ws-a/_archive/feat-2] 1' "$out_br" && has '[ws-b/feat-3] 1' "$out_br" \
   && [ $rc_win -eq 0 ] && has '★ Impact 2 (measured 2 · estimated 0) · 2026-02-15 ~ 2026-02-20 · by kr' "$out_win" \
   && has '[G2] 1' "$out_win" && has '[KR10] 1' "$out_win" && has '[hygiene] 1' "$out_win" \
   && ! has 'Trim bundle size' "$out_win" \
   && [ $rc_mar -eq 0 ] && has '★ Impact 1 (measured 0 · estimated 1)' "$out_mar" \
   && ! has 'Cut cold start time' "$out_mar" \
   && [ $rc_nogap -ne 0 ] && has 'ctx-impact: checklist not found:' "$out_nogap"; then
  ok "ctx-impact groups by rp/branch/kr across workspaces and _archive, filters by Date, and runs without strategy"
else
  bad "ctx-impact cli rc=$rc_rp/$rc_br/$rc_win/$rc_mar/$rc_nogap rp=$out_rp br=$out_br win=$out_win mar=$out_mar"
fi

# 25. str-status reports a broken .strategy symlink (and non-directory .strategy) instead of claiming not configured
CLONE_BRK=$S/clone-brk
mkdir -p "$CLONE_BRK"
cp -r "$SRC/bin" "$SRC/_template_strategy" "$CLONE_BRK/"
ln -s "$S/gone-strat" "$CLONE_BRK/.strategy"
out_link=$(cd "$S" && "$CLONE_BRK/bin/str-status" 2>&1); rc_link=$?
ln -s "$S/gone-env-strat" "$S/env-broken-strat"
out_env=$(cd "$S" && Z_AGENT_CONTEXT=$S/no-ctx Z_AGENT_STRATEGY=$S/env-broken-strat "$BIN/str-status" 2>&1); rc_env=$?
rm "$CLONE_BRK/.strategy"
echo not-a-dir > "$CLONE_BRK/.strategy"
out_file=$(cd "$S" && "$CLONE_BRK/bin/str-status" 2>&1); rc_file=$?
if [ $rc_link -ne 0 ] && has 'broken symlink' "$out_link" && has "$S/gone-strat" "$out_link" \
   && has 'ctx-setup --strategy' "$out_link" && ! has 'not configured' "$out_link" \
   && [ $rc_env -ne 0 ] && has 'broken symlink' "$out_env" && has "$S/gone-env-strat" "$out_env" \
   && ! has 'not configured' "$out_env" \
   && [ $rc_file -ne 0 ] && has 'not a directory' "$out_file" && ! has 'not configured' "$out_file"; then
  ok "str-status reports broken .strategy symlinks and non-directory paths with exit 1"
else
  bad "str-status broken .strategy rc=$rc_link/$rc_env/$rc_file link=$out_link env=$out_env file=$out_file"
fi

# 26. str-status still prints strategy summary when .context is a broken symlink
CLONE_BCTX=$S/clone-bctx
mkdir -p "$CLONE_BCTX" "$S/decoy-cwd/workspaces"
cp -r "$SRC/bin" "$SRC/_template_strategy" "$CLONE_BCTX/"
ln -s "$S/gone-ctx" "$CLONE_BCTX/.context"
ln -s "$STRAT" "$CLONE_BCTX/.strategy"
out_bctx=$(cd "$S/decoy-cwd" && "$CLONE_BCTX/bin/str-status" 2>&1); rc_bctx=$?
rm "$CLONE_BCTX/.strategy"
out_bctx_none=$(cd "$S/decoy-cwd" && "$CLONE_BCTX/bin/str-status" 2>&1); rc_bctx_none=$?
if [ $rc_bctx -eq 0 ] && has 'G1 Ship v1 release' "$out_bctx" \
   && ! has 'broken symlink' "$out_bctx" && ! has 'role-profile' "$out_bctx" \
   && [ $rc_bctx_none -eq 0 ] && has 'not configured' "$out_bctx_none" \
   && ! has 'broken symlink' "$out_bctx_none"; then
  ok "str-status works standalone even when .context is a broken symlink"
else
  bad "str-status broken .context rc=$rc_bctx/$rc_bctx_none out=$out_bctx none=$out_bctx_none"
fi

# 27. str-status warns on unknown active_layers names while ctx-status stays quiet (D55)
mkstrat "$S/typo" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [okr, non-goals, deadline, non-goals]
okr_file: okr/q.md
---
## Focus This Quarter
1. F-typo
MD
mkdir -p "$S/typo/okr" && printf -- '- KR9 ok\n' > "$S/typo/okr/q.md"
out_typo=$(sst "$S/typo"); rc_typo=$?
set_metrics '[KR9]'
out_cs_typo=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/typo "$BIN/ctx-status" 2>&1); rc_cs_typo=$?
if [ $rc_typo -eq 0 ] && has 'Unknown active_layers: non-goals, deadline (known: okr, promo, deadlines, non_goals).' "$out_typo" \
   && ! has 'Active layers missing file key' "$out_typo" \
   && [ $rc_cs_typo -eq 0 ] && ! has 'Unknown active_layers' "$out_cs_typo"; then
  ok "str-status warns on unknown active_layers names (deduplicated) and ctx-status stays quiet"
else
  bad "str-status unknown layers rc=$rc_typo/$rc_cs_typo str=$out_typo cs=$out_cs_typo"
fi

# 28. str-status warns when listed okr/promo layers omit or blank their file key (even with fallback files), while unset active_layers and ctx-status stay quiet
mkdir -p "$S/nokey/okr" "$S/nokey/promo"
printf -- '- KR9 fallback\n' > "$S/nokey/okr/2026-q4.md"
printf '| ID | Criterion | Scope | Delta |\n|---|---|---|---|\n| rp:NK1 | Fallback | team | Δ |\n' > "$S/nokey/promo/checklist.md"
mkstrat "$S/nokey" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [okr, promo]
promo_file: ""
---
## Focus This Quarter
1. F-nk
MD
out_nk=$(sst "$S/nokey" "$CTX"); rc_nk=$?
out_cs_nk=$(cd "$WT" && Z_AGENT_CONTEXT=$CTX2 Z_AGENT_STRATEGY=$S/nokey "$BIN/ctx-status" 2>&1); rc_cs_nk=$?
mkstrat "$S/nokey-unset" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
---
## Focus This Quarter
1. F-unset
MD
out_unset=$(sst "$S/nokey-unset"); rc_unset=$?
mkstrat "$S/nokey-badref" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [okr]
okr_file: okr/missing.md
---
## Focus This Quarter
1. F-badref
MD
out_badref=$(sst "$S/nokey-badref"); rc_badref=$?
mkstrat "$S/nokey-nofb" <<'MD'
---
as_of: 2026-01-01
review_by: 2099-12-31
active_layers: [promo]
---
## Focus This Quarter
1. F-nofb
MD
out_nofb=$(sst "$S/nokey-nofb" "$CTX"); rc_nofb=$?
if [ $rc_nk -eq 0 ] && has 'Active layers missing file key: okr (okr_file), promo (promo_file)' "$out_nk" \
   && ! has 'Missing referenced files' "$out_nk" \
   && [ $rc_nofb -eq 0 ] && has 'Active layers missing file key: promo (promo_file)' "$out_nofb" \
   && ! has 'okr (okr_file)' "$out_nofb" && ! has 'role-profile' "$out_nofb" \
   && [ $rc_cs_nk -eq 0 ] && ! has 'Active layers missing file key' "$out_cs_nk" \
   && [ $rc_unset -eq 0 ] && ! has '⚠' "$out_unset" \
   && [ $rc_badref -eq 0 ] && has 'Missing referenced files: okr_file (okr/missing.md)' "$out_badref" \
   && ! has 'Active layers missing file key' "$out_badref"; then
  ok "str-status warns when listed okr/promo lack file keys (with or without fallback files) while unset active_layers and ctx-status stay quiet"
else
  bad "str-status missing file key rc=$rc_nk/$rc_nofb/$rc_cs_nk/$rc_unset/$rc_badref nk=$out_nk nofb=$out_nofb cs=$out_cs_nk unset=$out_unset badref=$out_badref"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
