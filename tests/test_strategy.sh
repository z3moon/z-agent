#!/usr/bin/env bash
# Test standalone strategy layer: str-status, ctx-setup --strategy, active_layers, promo_file, and z-str-* skills.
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

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
