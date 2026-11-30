#!/usr/bin/env bash
# Dual-language parser compatibility (English canonical and Korean aliases),
# English templates, and English pre-commit hook checks.
#
# Usage  tests/test_i18n_parsers.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
SRC="$(cd "$BIN/.." && pwd -P)"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
export HOME=$S/home
export Z_AGENT_CONTEXT=$S/ctx
export Z_AGENT_STRATEGY=$S/strategy
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME" "$Z_AGENT_STRATEGY/okr" "$Z_AGENT_STRATEGY/promo"
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
has() { grep -qF -- "$1" <<<"$2"; }

git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
git init -q -b main "$S/repo" && git -C "$S/repo" commit -q --allow-empty -m init

# 1. Fresh English templates and zero-warning lifecycle
WT="$S/wt/wt-en"
git -C "$S/repo" worktree add -q -b wt-en "$WT" main
(cd "$WT" && "$BIN/ctx-init" >/dev/null 2>&1)
WS="$Z_AGENT_CONTEXT/workspaces/$(basename "$(dirname "$(python3 "$BIN/_ctx_links.py" get "$WT" worktree)")")"
C="$WS/wt-en"
H="$C/HANDOFF.md"

if has '## Goals & Metrics' "$(cat "$H")" && has '## Current Status' "$(cat "$H")" \
   && has '## Next Steps' "$(cat "$H")" && has '## Confirmed Decisions' "$(cat "$H")" \
   && has '## Dead Ends / Do Not Do' "$(cat "$H")" && has '## Key Files & Symbols' "$(cat "$H")" \
   && has '## Repro & Verify Commands' "$(cat "$H")" \
   && [ -f "$SRC/_template_backlog.md" ] \
   && ! grep -q '{{' "$H" "$C/TODO.md" "$WS/AGENTS.md" "$SRC/_template_backlog.md" \
   && ! python3 -c 'import sys; sys.exit(0 if any(0xac00 <= ord(ch) <= 0xd7a3 for p in sys.argv[1:] for ch in open(p, encoding="utf-8").read()) else 1)' \
      "$H" "$C/TODO.md" "$WS/AGENTS.md" "$SRC/_template_lesson.md" "$SRC/_template_backlog.md"; then
  ok "templates are English with placeholders substituted"
else
  bad "templates check failed"
fi

# The backlog lives in per-item files, so a new workspace gets no TODO.md.
if [ -f "$WS/AGENTS.md" ] && [ ! -e "$WS/TODO.md" ]; then
  ok "new workspace has no TODO.md"
else
  bad "workspace TODO.md exists: $(ls "$WS")"
fi

fm=$(sed -n '2,/^---$/p' "$SRC/_template_backlog.md" | sed 's/:.*//')
if [ "$(head -1 "$SRC/_template_backlog.md")" = "---" ] \
   && [ "$(printf '%s\n' $fm | tr '\n' ' ')" = "id status priority goal refs checked --- " ] \
   && grep -qx 'id: B<n>' "$SRC/_template_backlog.md" && grep -q '^# ' "$SRC/_template_backlog.md"; then
  ok "backlog template has the item frontmatter and an H1"
else
  bad "backlog template fields [$fm]"
fi

cat > "$Z_AGENT_STRATEGY/STRATEGY.md" <<'EOF'
---
as_of: 2026-01-01
review_by: 9999-12-31
---

# STRATEGY

## Focus This Quarter

1. KR1001 English focus item
EOF
printf -- '- KR1001 sample\n' > "$Z_AGENT_STRATEGY/okr/2026-q1.md"
python3 - "$H" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
open(p, "w").write(s.replace("metrics: []", "metrics: [KR1001]", 1))
PY

out_st=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc_st=$?
out_dc=$(cd "$WT" && "$BIN/ctx-decide" 2>&1); rc_dc=$?
out_sv=$(cd "$WT" && "$BIN/ctx-save" "english init" 2>&1); rc_sv=$?
out_go=$(cd "$WT" && "$BIN/ctx-start" --session sid-en-init 2>&1); rc_go=$?
out_ls=$(cd "$WT" && "$BIN/ctx-lessons" 2>&1); rc_ls=$?
out_im0=$("$BIN/ctx-impact" 2>&1); rc_im0=$?
if [ $rc_st -eq 0 ] && [ $rc_dc -eq 0 ] && [ $rc_sv -eq 0 ] && [ $rc_go -eq 0 ] \
   && [ $rc_ls -eq 0 ] && [ $rc_im0 -eq 0 ] \
   && has 'KR1001 English focus item' "$out_st" \
   && has 'Confirmed Decisions : 0 items 0 lines' "$out_st" && has 'Dead Ends           : 0 items 0 lines' "$out_st" \
   && ! has '⚠' "$out_st" && ! has '⚠' "$out_go" && ! has 'decision check found' "$out_sv"; then
  ok "fresh English context passes status, decide, save, start, lessons, and impact with zero warnings"
else
  bad "fresh English context rc=$rc_st/$rc_dc/$rc_sv/$rc_go/$rc_ls/$rc_im0 st=[$out_st] dc=[$out_dc] sv=[$out_sv]"
fi

# 2. English decisions, case-insensitive fields, decider boundaries, dead ends health check
today=$(date +%F)
T="$C/history/$today-en.md"
cat > "$C/history/2026-01-02-old-en.md" <<'EOF'
# 2026-01-02 — Legacy English history

## ✓ Decision: Legacy English decision
- Rationale: old

## ✓ Decision (revised): Revised legacy English decision

```markdown
## ✓ Decision: D99 fenced decision is ignored
```
EOF
cat > "$T" <<'EOF'
# Today — English decisions

## ✓ Decision: D1 User choice

- Decider: user
- Context: initial check
> user quote
- Rationale: fast
- Alternatives: slow
- Cost: low

## ✓ Decision: D2 Approved override

- Decider: Agent proposed, user approved
- Context: followup
- Rationale: safer
- Alternatives: keep D1
- Cost: medium
- Supersedes: D1

## ✓ Decision: D3 Agent choice with mixed case fields

- decider: AGENT
- context: internal detail
- rationale: clean
- alternatives: messy
- COST: low
EOF
out=$(cd "$WT" && "$BIN/ctx-decide" 2>&1); rc=$?
if [ $rc -eq 0 ] && has '5 decisions · new format 3 (complete 3) · legacy 2' "$out" \
   && has 'deciders: user 1 · agent proposed, user approved 1 · agent 1 · unknown 2' "$out" \
   && has 'superseded 1 · active outside HANDOFF 4' "$out" && has 'next ID: D4' "$out"; then
  ok "English decisions parse counts, deciders, legacy titles, and supersedes"
else
  bad "English decisions rc=$rc $out"
fi

cp "$T" "$S/t.good"
cat >> "$T" <<'EOF'

## ✓ Decision: D4 Bad decider

- Decider: users
- Context: test
- Rationale: test
- Alternatives: test

## ✓ Decision: D5 Another bad decider

- Decider: agentic
- Context: test
- Rationale: test
- Alternatives: test
- Cost: low
EOF
out=$(cd "$WT" && "$BIN/ctx-decide" 2>&1); rc=$?
if [ $rc -eq 1 ] && has ' D4 ' "$out" && has ' D5 ' "$out" && has 'missing Cost field' "$out" \
   && [ "$(grep -c 'Decider must be one of' <<<"$out")" = 2 ]; then
  ok "English decider boundary rejects users/agentic and catches missing Cost"
else
  bad "English decider boundary rc=$rc $out"
fi
cp "$S/t.good" "$T"

printf '# day\n\n## ✓ Decision: Missing ID\n' > "$C/history/2026-11-22-noid.md"
out=$(python3 "$BIN/_ctx_decisions.py" report "$C" 2026-11-22 ws/wt-en 2>&1); rc=$?
rm "$C/history/2026-11-22-noid.md"
if [ $rc -eq 1 ] && has 'history/2026-11-22-noid.md:3' "$out"; then
  ok "English decision without ID is caught after cutoff date"
else
  bad "English missing ID rc=$rc $out"
fi

python3 - "$H" "$today" <<'PY'
import sys
p, today = sys.argv[1:3]
s = open(p).read()
s = s.replace("## Confirmed Decisions\n",
              "## Confirmed Decisions\n\n"
              "- D2 Approved override -> [today](history/%s-en.md)\n"
              "- D3 Agent choice -> [today](history/%s-en.md)\n"
              "- Legacy -> [old](history/2026-01-02-old-en.md)\n" % (today, today), 1)
s = s.replace("## Dead Ends / Do Not Do\n",
              "## Dead Ends / Do Not Do\n\n"
              "- Bloated item\n  extra line 1\n  extra line 2\n", 1)
open(p, "w").write(s)
PY
out_dc=$(cd "$WT" && "$BIN/ctx-decide" 2>&1); rc_dc=$?
out_st=$(cd "$WT" && "$BIN/ctx-status" 2>&1); rc_st=$?
if [ $rc_dc -eq 0 ] && has 'active outside HANDOFF 0' "$out_dc" \
   && [ $rc_st -eq 0 ] && has 'Confirmed Decisions : 3 items 3 lines (1.0 lines/item)' "$out_st" \
   && has 'Dead Ends           : 1 items 3 lines (3.0 lines/item)' "$out_st" \
   && has "⚠ 'Dead Ends' averages 3.0 lines/item" "$out_st"; then
  ok "English HANDOFF Confirmed Decisions and Dead Ends health check work"
else
  bad "English HANDOFF checks rc=$rc_dc/$rc_st dc=[$out_dc] st=[$out_st]"
fi

# 3. English impacts, ctx-impact, checklist resolution, ctx-archive gate
cat >> "$T" <<'EOF'

## ★ Impact: English measured fix

- KR: KR1001
- Change: Measured — cut startup latency by 40%
- Evidence: PR #101
- rp: rp:EN-1
- Beneficiary: Alice
- Date: 2026-02-10

## ★ Impact: English measured dash variant

- KR: hygiene
- Change: Measured -- fixed memory leak
- Evidence: PR #102
- rp: rp:EN-2
- Date: 2026-02-12

## ★ Impact: English estimated design

- KR: KR1001
- Change: Estimated — expected 20% size drop
- Evidence: doc link
- Date: 2026-02-15
EOF
out_st=$(cd "$WT" && "$BIN/ctx-status" 2>&1)
out_im=$(cd "$WT" && "$BIN/ctx-impact" --since 2026-02-01 --until 2026-02-28 2>&1); rc_im=$?
if [ $rc_im -eq 0 ] && has '★ Impact 3' "$out_st" \
   && has '★ Impact 3 (measured 2 · estimated 1)' "$out_im" \
   && has '2026-02-10 measured English measured fix' "$out_im" \
   && has '2026-02-12 measured English measured dash variant' "$out_im" \
   && has '2026-02-15 estimated English estimated design' "$out_im" \
   && has 'evidence: PR #101' "$out_im"; then
  ok "English impacts parse KR/Change/Evidence/rp/Date and measured/estimated"
else
  bad "English impacts rc=$rc_im st=[$out_st] im=[$out_im]"
fi

cat > "$Z_AGENT_STRATEGY/promo/staff-checklist.md" <<'EOF'
| ID | Item | Status |
|---|---|---|
| rp:EN-1 | Covered item | Δ |
| rp:GAP-ST | Missing staff gap | Δ |
EOF
out_g1=$("$BIN/ctx-impact" --gaps 2>&1); rc_g1=$?
cat > "$Z_AGENT_STRATEGY/promo/checklist.md" <<'EOF'
| ID | Item | Status |
|---|---|---|
| rp:EN-1 | Covered item | Δ |
| rp:GAP-GEN | Missing generic gap | Δ |
EOF
out_g2=$("$BIN/ctx-impact" --gaps 2>&1); rc_g2=$?
if [ $rc_g1 -eq 0 ] && has 'Role-profile gaps without evidence' "$out_g1" && has 'rp:GAP-ST' "$out_g1" && ! has 'rp:EN-1' "$out_g1" \
   && [ $rc_g2 -eq 0 ] && has 'rp:GAP-GEN' "$out_g2" && ! has 'rp:GAP-ST' "$out_g2"; then
  ok "ctx-impact --gaps resolves checklist.md > *checklist*.md"
else
  bad "checklist resolution rc=$rc_g1/$rc_g2 g1=[$out_g1] g2=[$out_g2]"
fi

WT_AR="$S/wt/wt-ar"
git -C "$S/repo" worktree add -q -b wt-ar "$WT_AR" main
(cd "$WT_AR" && "$BIN/ctx-init" >/dev/null 2>&1)
CAR="$WS/wt-ar"
out_ar1=$(cd "$WT_AR" && "$BIN/ctx-archive" wt-ar --merged 2>&1); rc_ar1=$?
printf '# day\n\n## ★ Impact no colon\n\n- KR: hygiene\n- Change: Measured — done\n- Evidence: PR #103\n' > "$CAR/history/$today-ar.md"
out_st_nc=$(cd "$WT_AR" && "$BIN/ctx-status" 2>&1)
out_ar_nc=$(cd "$WT_AR" && "$BIN/ctx-archive" wt-ar --merged 2>&1); rc_ar_nc=$?
printf '# day\n\n## ★ Impact: landed fix\n\n- KR: hygiene\n- Change: Measured — done\n- Evidence: PR #103\n' > "$CAR/history/$today-ar.md"
out_ar2=$(cd "$WT_AR" && "$BIN/ctx-archive" wt-ar --merged --keep-worktree 2>&1); rc_ar2=$?
if [ $rc_ar1 -ne 0 ] && [ $rc_ar_nc -ne 0 ] && has '★ Impact 0' "$out_st_nc" \
   && [ $rc_ar2 -eq 0 ] && [ -d "$WS/_archive/wt-ar" ]; then
  ok "ctx-archive --merged and ctx-status require colon on English ## ★ Impact heading"
else
  bad "ctx-archive English impact rc=$rc_ar1/$rc_ar_nc/$rc_ar2 out1=[$out_ar1] nc=[$out_ar_nc] st=[$out_st_nc] out2=[$out_ar2]"
fi

# 4. Mixed Korean + English context (existing Korean HANDOFF + new English decision)
WT_MIX="$S/wt/wt-mix"
git -C "$S/repo" worktree add -q -b wt-mix "$WT_MIX" main
(cd "$WT_MIX" && "$BIN/ctx-init" >/dev/null 2>&1)
CMIX="$WS/wt-mix"
cat > "$CMIX/HANDOFF.md" <<EOF
---
workspace: $(basename "$WS")
branch_dir: wt-mix
branch: wt-mix
bug:
issue:
metrics: [KR1001]
tier: lite
status: active
created: 2026-01-01
updated: $today
sessions: []
worktrees:
  - host: $WT_MIX
---

## 목표·지표

- 지표: KR1001

## 현재 상태

한국어 기존 상태 문장. 두 번째 문장.

## 다음 할 일

[TODO.md](TODO.md) 참조.

## 확정된 결정

- D2 English replacement → [today](history/$today-mix.md)

## 막다른 길 / 하지 말 것

- 하지 말 것 → [old](history/2026-01-01-ko.md)

## 핵심 파일·심볼

## 재현·검증 커맨드

\`\`\`bash
\`\`\`
EOF
cat > "$CMIX/history/2026-01-01-ko.md" <<'EOF'
# 2026-01-01 — 기존 한국어 기록

## ✓ 결정: D1 한국어 결정

- 결정자: 사용자
- 맥락: 기존 작업
- 근거: 이유
- 대안: 없음
- 비용: 낮음

## ★ 성과: 한국어 실측 성과

- KR: KR1001
- 변화: 실측 — 10% 빨라졌다
- 증거: PR #50
- rp: rp:KO-1
- 수혜자·증언: bob
- 날짜: 2026-02-11
EOF
cat > "$CMIX/history/$today-mix.md" <<'EOF'
# Today — Mixed English decision

## ✓ Decision: D2 English decision superseding Korean D1

- Decider: agent proposed, user approved
- Context: follow-up in English
- Rationale: simpler
- Alternatives: keep D1
- Cost: low
- Supersedes: D1
EOF

# Korean STRATEGY.md compatibility
cat > "$Z_AGENT_STRATEGY/STRATEGY.md" <<'EOF'
---
as_of: 2026-01-01
review_by: 9999-12-31
---

## 이번 분기 집중

1. KR1001 한국어 집중 항목
EOF

out_dc=$(cd "$WT_MIX" && "$BIN/ctx-decide" 2>&1); rc_dc=$?
out_st=$(cd "$WT_MIX" && "$BIN/ctx-status" 2>&1); rc_st=$?
out_ss=$("$BIN/str-status" 2>&1); rc_ss=$?
out_im=$("$BIN/ctx-impact" --since 2026-02-01 --until 2026-02-28 2>&1); rc_im=$?
if [ $rc_dc -eq 0 ] && has '2 decisions · new format 2 (complete 2)' "$out_dc" \
   && has 'deciders: user 1 · agent proposed, user approved 1 · agent 0 · unknown 0' "$out_dc" \
   && has 'superseded 1 · active outside HANDOFF 0' "$out_dc" && has 'next ID: D3' "$out_dc" \
   && [ $rc_st -eq 0 ] && has 'KR1001 한국어 집중 항목' "$out_st" && has '★ Impact 1' "$out_st" \
   && has 'Confirmed Decisions : 1 items 1 lines' "$out_st" && has 'Dead Ends           : 1 items 1 lines' "$out_st" \
   && ! has '⚠' "$out_st" \
   && [ $rc_ss -eq 0 ] && has 'KR1001 한국어 집중 항목' "$out_ss" && ! has '⚠' "$out_ss" \
   && [ $rc_im -eq 0 ] && has '★ Impact 4 (measured 3 · estimated 1)' "$out_im" \
   && has '2026-02-11 measured 한국어 실측 성과' "$out_im"; then
  ok "mixed Korean and English history/HANDOFF/STRATEGY/impacts parse cleanly"
else
  bad "mixed context rc=$rc_dc/$rc_st/$rc_ss/$rc_im dc=[$out_dc] st=[$out_st] ss=[$out_ss] im=[$out_im]"
fi

# 4b. Korean colonless heading rejected, Korean estimated/measured accepted, and missing Change reported as unknown with lint warning
cat >> "$CMIX/history/$today-mix.md" <<'EOF'

## ★ 성과: 한국어 추정 성과

- KR: KR1001
- 변화: 추정 — 크기 5% 감소 예상
- 증거: 설계 문서
- 날짜: 2026-02-16
EOF
out_dc_ko=$(cd "$WT_MIX" && "$BIN/ctx-decide" 2>&1); rc_dc_ko=$?
cat > "$CMIX/history/2026-02-17-legacy-ko.md" <<'EOF'
# 2026-02-17 — Legacy shape without KR or Change

## ★ 성과 콜론 없음

- KR: hygiene
- 변화: 실측 — 무시됨
- 증거: PR #51

## ★ 성과: hygiene — 옛 형식 (실측)

- 증거: 표 참조
EOF
out_st_ko=$(cd "$WT_MIX" && "$BIN/ctx-status" 2>&1)
out_im_ko=$("$BIN/ctx-impact" --since 2026-02-01 --until 2026-02-28 2>&1); rc_im_ko=$?
if [ $rc_dc_ko -eq 0 ] && has '★ Impact 3' "$out_st_ko" \
   && [ $rc_im_ko -eq 0 ] && has '★ Impact 6 (measured 3 · estimated 2 · unknown 1)' "$out_im_ko" \
   && has '2026-02-16 estimated 한국어 추정 성과' "$out_im_ko" \
   && has '2026-02-17 unknown hygiene — 옛 형식 (실측)' "$out_im_ko" \
   && ! has '콜론 없음' "$out_im_ko" \
   && has '⚠ Impact lint' "$out_im_ko" && has 'missing KR field' "$out_im_ko" \
   && has 'missing Change field' "$out_im_ko" && has 'missing a colon' "$out_im_ko"; then
  ok "Korean impact colonless skipped, 추정 accepted, and missing Change reports unknown with lint warning"
else
  bad "Korean impact lint rc=$rc_dc_ko/$rc_im_ko dc=[$out_dc_ko] st=[$out_st_ko] im=[$out_im_ko]"
fi

# 5. Dir mode topic table extracts first sentence from both English and Korean Current Status
N=$HOME/notes-i18n
mkdir -p "$N"
(cd "$N" && "$BIN/ctx-init" --on --topic en-t >/dev/null 2>&1)
(cd "$N" && "$BIN/ctx-init" --on --topic ko-t >/dev/null 2>&1)
W=$Z_AGENT_CONTEXT/workspaces/notes-i18n
python3 - "$W/en-t/HANDOFF.md" "$W/ko-t/HANDOFF.md" <<'PY'
import sys
p_en, p_ko = sys.argv[1:3]
s_en = open(p_en).read()
open(p_en, "w").write(s_en.replace("Work has not started yet.", "English first sentence. Second sentence."))
s = open(p_ko).read()
s = s.replace("## Current Status", "## 현재 상태").replace("Work has not started yet.", "한국어 첫 문장. 둘째 문장.")
open(p_ko, "w").write(s)
PY
out_dir=$(cd "$N" && "$BIN/ctx-start" --session sid-i18n 2>&1); rc_dir=$?
if [ $rc_dir -eq 0 ] && has 'English first sentence.' "$out_dir" && ! has 'Second sentence.' "$out_dir" \
   && has '한국어 첫 문장.' "$out_dir" && ! has '둘째 문장.' "$out_dir"; then
  ok "dir mode topic table parses both English ## Current Status and Korean ## 현재 상태"
else
  bad "dir mode topic table rc=$rc_dir $out_dir"
fi

# 6. pre-commit hook messages are English and block >5MB files
BIGREPO=$S/bigrepo
git init -q -b main "$BIGREPO"
git -C "$BIGREPO" config core.hooksPath "$SRC/.githooks"
python3 -c 'import sys; open(sys.argv[1], "wb").write(b"x" * (5 * 1024 * 1024 + 1))' "$BIGREPO/big.bin"
git -C "$BIGREPO" add big.bin
out_hook=$(git -C "$BIGREPO" commit -m "big" 2>&1); rc_hook=$?
if [ $rc_hook -ne 0 ] && has 'exceeds the 5MB limit' "$out_hook" && has '--no-verify' "$out_hook" \
   && ! python3 -c 'import sys; sys.exit(0 if any(0xac00 <= ord(ch) <= 0xd7a3 for ch in sys.argv[1]) else 1)' "$out_hook"; then
  ok "pre-commit blocks >5MB file with English message"
else
  bad "pre-commit rc=$rc_hook $out_hook"
fi

# 7. ctx-impact edge cases (date validation, bold labels, KR prose, abandoned skip, dedupe, non-UTF-8)
IMP_CTX=$S/imp-ctx
IMP_STRAT=$S/imp-strat
mkdir -p "$IMP_CTX/workspaces/ws1/b1/history" "$IMP_CTX/workspaces/ws1/b2/history" \
         "$IMP_CTX/workspaces/ws1/_archive/b3/history" "$IMP_CTX/workspaces/ws1/b4/history" \
         "$IMP_STRAT/promo"
cat > "$IMP_STRAT/STRATEGY.md" <<'EOF'
---
as_of: 2026-01-01
review_by: 9999-12-31
active_layers: [promo]
promo_file: promo/checklist.md
---

## Focus This Quarter

1. KR100 sample
EOF
python3 - "$IMP_STRAT/promo/checklist.md" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"| ID | Item | Status |\n|---|---|---|\n| rp:BOLD | Bold item \xe9 | \xce\x94 |\n| rp:ABAND | Abandoned item | \xce\x94 |\n")
PY
cat > "$IMP_CTX/workspaces/ws1/b1/history/2026-03-05-bold.md" <<'EOF'
# 2026-03-05 — Bold labels, comments, tilde fences, subheading

## ★ Impact: Bold impact entry

- **KR**: KR100
- **Change:** Measured — cut latency 10%

### Details

* **Evidence**: PR #10
- **rp**: rp:BOLD

<!--
## ★ Impact: Commented impact is ignored
- KR: KR999
- Change: Measured — nope
- Evidence: PR #0
-->

~~~markdown
## ★ Impact: Tilde fenced impact is ignored
- KR: KR999
- Change: Measured — nope
- Evidence: PR #0
~~~
EOF
cat > "$IMP_CTX/workspaces/ws1/b2/history/2026-03-06-prose.md" <<'EOF'
# 2026-03-06 — Prose in KR and bad explicit Date

## ★ Impact: Prose KR entry

- KR: hygiene (no matching KR)
- Change: Measured — cleaned up
- Evidence: PR #11
- Date: 2026-3-6
EOF
printf -- '---\nstatus: abandoned\n---\n' > "$IMP_CTX/workspaces/ws1/_archive/b3/HANDOFF.md"
cat > "$IMP_CTX/workspaces/ws1/_archive/b3/history/2026-03-07-aband.md" <<'EOF'
# 2026-03-07 — Abandoned context impact

## ★ Impact: Abandoned work

- KR: KR200
- Change: Estimated — never landed
- Evidence: draft doc
- rp: rp:ABAND
EOF
cat > "$IMP_CTX/workspaces/ws1/b4/history/2026-03-08-dup.md" <<'EOF'
# 2026-03-08 — Duplicate Estimated and Measured

## ★ Impact: Startup 20% faster

- KR: KR300
- Change: Estimated — 20%
- Evidence: design doc

## ★ Impact: Startup 20% faster

- KR: KR300
- Change: Measured — 19%
- Evidence: PR #12
EOF
python3 - "$IMP_CTX/workspaces/ws1/b4/history/2026-03-09-latin1.md" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"# 2026-03-09 \x97 bad utf8 \xff\xfe\n")
PY

imp() { Z_AGENT_CONTEXT=$IMP_CTX Z_AGENT_STRATEGY=$IMP_STRAT "$BIN/ctx-impact" "$@" 2>&1; }
out_bad1=$(imp --since 2026-1-1); rc_bad1=$?
out_bad2=$(imp --since 2026-02-30); rc_bad2=$?
out_bad3=$(imp --until not-a-date); rc_bad3=$?
out_bad4=$(imp --since 2026-04-01 --until 2026-03-01); rc_bad4=$?
if [ $rc_bad1 -ne 0 ] && has 'YYYY-MM-DD' "$out_bad1" \
   && [ $rc_bad2 -ne 0 ] && has 'YYYY-MM-DD' "$out_bad2" \
   && [ $rc_bad3 -ne 0 ] && has 'YYYY-MM-DD' "$out_bad3" \
   && [ $rc_bad4 -ne 0 ] && has 'after --until' "$out_bad4"; then
  ok "ctx-impact rejects unpadded, invalid, and inverted --since/--until dates"
else
  bad "ctx-impact date validation rc=$rc_bad1/$rc_bad2/$rc_bad3/$rc_bad4 [$out_bad1] [$out_bad2] [$out_bad3] [$out_bad4]"
fi

out_all=$(imp --since 2026-01-01); rc_all=$?
if [ $rc_all -eq 0 ] && has '★ Impact 3 (measured 3 · estimated 0)' "$out_all" \
   && has '[KR100] 1' "$out_all" && has 'evidence: PR #10' "$out_all" \
   && has '[KR300] 1' "$out_all" && has 'evidence: PR #12' "$out_all" \
   && has '[(untagged)] 1' "$out_all" \
   && ! has '[(no]' "$out_all" && ! has '[matching]' "$out_all" \
   && ! has 'KR999' "$out_all" && ! has 'Abandoned work' "$out_all" && ! has 'KR200' "$out_all" \
   && has 'invalid KR token(s) hygiene (no matching KR)' "$out_all" \
   && has 'invalid Date 2026-3-6' "$out_all" \
   && has 'duplicate impact title' "$out_all"; then
  ok "ctx-impact handles bold labels, comments/~~~, comma-only KR, bad Date, abandoned skip, dedupe, and non-UTF-8"
else
  bad "ctx-impact robustness rc=$rc_all $out_all"
fi

out_gaps=$(imp --gaps); rc_gaps=$?
out_str=$(Z_AGENT_CONTEXT=$IMP_CTX Z_AGENT_STRATEGY=$IMP_STRAT "$BIN/str-status" 2>&1); rc_str=$?
if [ $rc_gaps -eq 0 ] && ! has 'rp:BOLD' "$out_gaps" && has 'rp:ABAND' "$out_gaps" \
   && [ $rc_str -eq 0 ] && has 'rubric    : 1 role-profile delta item(s)' "$out_str"; then
  ok "ctx-impact --gaps and str-status skip abandoned rp, credit bold rp, and survive non-UTF-8 files"
else
  bad "ctx-impact --gaps/str-status rc=$rc_gaps/$rc_str gaps=[$out_gaps] str=[$out_str]"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
