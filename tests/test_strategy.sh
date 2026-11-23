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
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID Z_AGENT_CONTEXT Z_AGENT_STRATEGY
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

# 12. Listed layers without their section warn; Korean Focus alias; missing promo_file (E9d)
mkstrat "$S/e9d" <<'MD'
---
as_of: 2026-11-06
review_by: 2099-01-05
active_layers: [okr, promo, deadlines, non_goals]
okr_file: okr/q.md
promo_file: promo/missing.md
---
# STRATEGY
## 목표
x
## 이번 분기 집중
1. F-d
## KPI 계층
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
---
## Focus This Quarter
1. F-f
## Deadlines & Gates
- 2099-01-01 — gate-f
## Non-Goals
- NG-f
MD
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
python3 - "$WT/.agent-context/HANDOFF.md" <<'PY'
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

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
