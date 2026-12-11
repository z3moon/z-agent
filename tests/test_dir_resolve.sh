#!/usr/bin/env bash
# Test dir-mode topic resolution across ctx-status, ctx-save, ctx-workspace, ctx-lessons, and ctx-promote.
#
# Usage  tests/test_dir_resolve.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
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

W=$Z_AGENT_CONTEXT/workspaces
mkdir -p "$HOME"
git init -q -b main "$Z_AGENT_CONTEXT"
git -C "$Z_AGENT_CONTEXT" commit -q --allow-empty -m seed
data_status() { git -C "$Z_AGENT_CONTEXT" status --porcelain; }
data_head() { git -C "$Z_AGENT_CONTEXT" rev-parse HEAD; }
data_commit() { git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m "$1"; }
last_msg() { git -C "$Z_AGENT_CONTEXT" log -1 --format=%s; }
on() { (cd "$1" && shift && "$BIN/ctx-init" --on "$@" >/dev/null 2>&1); }
bind() {
  python3 - "$@" <<'PY'
import re, sys
path, ids = sys.argv[1], sys.argv[2:]
s = open(path).read()
block = "sessions:" + "".join("\n  - " + i for i in ids) if ids else "sessions: []"
s = re.sub(r"^sessions:.*\n( *- .*\n)*", block + "\n", s, count=1, flags=re.M)
open(path, "w").write(s)
PY
}
r()  { local d=$1 c=$2; shift 2; (cd "$d" && "$BIN/$c" "$@" 2>&1); }
ag() { local i=$1 d=$2 c=$3; shift 3; (cd "$d" && ANTIGRAVITY_CONVERSATION_ID=$i "$BIN/$c" "$@" 2>&1); }
cx() { local i=$1 d=$2 c=$3; shift 3; (cd "$d" && CODEX_THREAD_ID=$i "$BIN/$c" "$@" 2>&1); }
cl() { local i=$1 d=$2 c=$3; shift 3; (cd "$d" && CLAUDE_CODE_SESSION_ID=$i "$BIN/$c" "$@" 2>&1); }
topic_of() { sed -n 's/^topic     : //p' <<<"$1"; }

# Single topic
N=$HOME/notes
mkdir -p "$N"
on "$N"
out=$(r "$N" ctx-status); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = main ] && grep -qxF "context   : $W/notes/main" <<<"$out" \
   && ! grep -q '^branch' <<<"$out" && grep -q '^--- Recent history ---$' <<<"$out"; then
  ok "single topic resolves without session ID"; else bad "single topic rc=$rc $out"; fi
if grep -qxF '[-] changed files >= 10 : -   (skipped in dir mode)' <<<"$out" \
   && grep -A1 -x -- '--- Cleanup candidates (fully merged into main) ---' <<<"$out" | grep -qx '  (skipped in dir mode)' \
   && ! grep -q '^Note: squash' <<<"$out"; then
  ok "non-git dir skips changed files and cleanup candidates"; else bad "reduced features $out"; fi
out=$(ag no-such-sid "$N" ctx-status); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = main ]; then
  ok "unbound session ID still resolves single topic"; else bad "unbound single rc=$rc $out"; fi

# Two topics
on "$N" --topic b
HM=$W/notes/main/HANDOFF.md
HB=$W/notes/b/HANDOFF.md
bind "$HM" sid-a
bind "$HB" sid-b
out=$(r "$N" ctx-status); rc=$?
if [ $rc -ne 0 ] && grep -q 'cannot determine topic' <<<"$out" && grep -q 'b, main' <<<"$out" \
   && ! grep -q '^--- promotion triggers' <<<"$out"; then
  ok "two topics without session ID or --topic stops and lists topics"; else bad "two topics rc=$rc $out"; fi
out=$(ag sid-b "$N" ctx-status); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = b ] && grep -qxF "context   : $W/notes/b" <<<"$out"; then
  ok "resolves topic by Antigravity session ID"; else bad "Antigravity ID rc=$rc $out"; fi
out=$(cx sid-a "$N" ctx-status); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = main ]; then
  ok "resolves topic by Codex session ID"; else bad "Codex ID rc=$rc $out"; fi
out=$(cl sid-b "$N" ctx-status); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = b ]; then
  ok "resolves topic by Claude Code session ID"; else bad "Claude Code ID rc=$rc $out"; fi
out=$(ag no-such-sid "$N" ctx-status); rc=$?
if [ $rc -ne 0 ] && grep -q 'cannot determine topic' <<<"$out"; then
  ok "unbound session ID stops with multiple topics"; else bad "unbound two rc=$rc $out"; fi

# --topic verification
out=$(ag sid-b "$N" ctx-status --topic b); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = b ]; then
  ok "--topic matching bound topic succeeds"; else bad "--topic match rc=$rc $out"; fi
out=$(ag sid-b "$N" ctx-status --topic main); rc=$?
if [ $rc -ne 0 ] && grep -q 'is bound to topic' <<<"$out" && ! grep -q '^--- promotion triggers' <<<"$out"; then
  ok "--topic mismatching bound topic stops"; else bad "--topic mismatch rc=$rc $out"; fi
out=$(r "$N" ctx-status --topic b); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = b ]; then
  ok "uses --topic when no session ID is set"; else bad "no ID --topic rc=$rc $out"; fi
out=$(ag no-such-sid "$N" ctx-status --topic b); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = b ]; then
  ok "uses --topic when session ID is unbound"; else bad "unbound --topic rc=$rc $out"; fi
out=$(r "$N" ctx-status --topic nope); rc=$?
if [ $rc -ne 0 ] && grep -q 'topic nope does not exist' <<<"$out" && grep -q 'b, main' <<<"$out"; then
  ok "unknown topic stops and lists existing topics"; else bad "unknown topic rc=$rc $out"; fi
for t in '../x' '..\x' '_archive' '_lessons' '-x' '///' 'café' '/_archive' 'foo.' 'con/' ''; do
  out=$(r "$N" ctx-status --topic "$t"); rc=$?
  if [ $rc -ne 0 ] && grep -v '^ctx: .* overridden by Z_AGENT_' <<<"$out" | grep -q '^ctx: '; then
    ok "rejects --topic '$t'"
  else
    bad "accepted --topic '$t' rc=$rc $out"
  fi
done
out=$(r "$N" ctx-status --topic); rc=$?
if [ $rc -ne 0 ] && grep -q -- '--topic requires' <<<"$out"; then ok "rejects missing --topic value"; else bad "missing --topic rc=$rc $out"; fi

# Duplicate binding across topics
bind "$HM" sid-a sid-x
bind "$HB" sid-b sid-x
out=$(ag sid-x "$N" ctx-status); rc=$?
out2=$(ag sid-x "$N" ctx-status --topic b); rc2=$?
if [ $rc -ne 0 ] && [ $rc2 -ne 0 ] && grep -q 'bound to multiple topics' <<<"$out" && grep -q 'b, main' <<<"$out" \
   && grep -q 'bound to multiple topics' <<<"$out2"; then
  ok "session ID bound to multiple topics stops even with --topic"; else bad "multi-bound rc=$rc/$rc2 $out $out2"; fi
bind "$HM" sid-a
bind "$HB" sid-b

# Conflicting session env vars
out=$(cd "$N" && ANTIGRAVITY_CONVERSATION_ID=sid-a CODEX_THREAD_ID=sid-b "$BIN/ctx-status" 2>&1); rc=$?
out2=$(cd "$N" && ANTIGRAVITY_CONVERSATION_ID=sid-a CODEX_THREAD_ID=sid-a "$BIN/ctx-status" 2>&1); rc2=$?
if [ $rc -ne 0 ] && grep -q 'conflicting session ID' <<<"$out" && [ $rc2 -eq 0 ] && [ "$(topic_of "$out2")" = main ]; then
  ok "stops on conflicting session env vars and succeeds when equal"; else bad "two env vars rc=$rc/$rc2 $out $out2"; fi
out=$(cd "$N" && CODEX_THREAD_ID=sid-a CLAUDE_CODE_SESSION_ID=sid-b "$BIN/ctx-status" 2>&1); rc=$?
out2=$(cd "$N" && ANTIGRAVITY_CONVERSATION_ID=sid-b CLAUDE_CODE_SESSION_ID=sid-b "$BIN/ctx-status" 2>&1); rc2=$?
if [ $rc -ne 0 ] && grep -q 'conflicting session ID' <<<"$out" && [ $rc2 -eq 0 ] && [ "$(topic_of "$out2")" = b ]; then
  ok "Claude Code env var follows the same conflict check"; else bad "Claude env var rc=$rc/$rc2 $out $out2"; fi

# Non-topic directories ignored
mkdir -p "$W/notes/_archive/old" "$W/notes/junk"
printf -- '---\ntopic: old\nsessions:\n  - sid-b\n---\n' > "$W/notes/_archive/old/HANDOFF.md"
out=$(ag sid-b "$N" ctx-status); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = b ]; then
  ok "ignores _archive and directories without HANDOFF"; else bad "_archive rc=$rc $out"; fi
rm -rf "$W/notes/junk"

# Disabled or mismatched directories
mkdir -p "$N/sub"
out=$(ag sid-a "$N/sub" ctx-status); rc=$?
if [ $rc -ne 0 ] && grep -q 'not a linked worktree' <<<"$out"; then
  ok "non-git subdirectory is not enabled"; else bad "subdir rc=$rc $out"; fi
mkdir -p "$HOME/d2" "$S/elsewhere"; python3 "$BIN/_ctx_links.py" set "$HOME/d2" dir d2 "$S/elsewhere"
out=$(r "$HOME/d2" ctx-status); rc=$?
if [ $rc -ne 0 ] && grep -q 'does not point to this directory' <<<"$out" && [ -z "$(ls -A "$S/elsewhere")" ]; then
  ok "stops when local binding points elsewhere"; else bad "other link rc=$rc $out"; fi
(cd "$N" && "$BIN/ctx-init" --off >/dev/null 2>&1)
out=$(ag sid-a "$N" ctx-status); rc=$?
if [ $rc -ne 0 ] && grep -q 'not a linked worktree' <<<"$out"; then
  ok "stops after --off"; else bad "disabled rc=$rc $out"; fi
on "$N" --topic main

# ctx-save
git -C "$Z_AGENT_CONTEXT" add -A && git -C "$Z_AGENT_CONTEXT" commit -q -m binds
python3 - "$HM" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
open(sys.argv[1], "w").write(re.sub(r"^updated: .*$", "updated: 2000-01-01", s, count=1, flags=re.M))
PY
data_commit old-date
echo a-note >> "$HM"
echo b-wip >> "$W/notes/b/TODO.md"
out=$(ag sid-a "$N" ctx-save "msg a"); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
line_save=$(grep -n 'notes/main: msg a' <<<"$out" | head -1 | cut -d: -f1)
line_warn=$(grep -n 'other topics have unsaved changes' <<<"$out" | head -1 | cut -d: -f1)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/main: msg a" ] && [ "$files" = "workspaces/notes/main/HANDOFF.md" ] \
   && grep -qx "updated: $(date +%F)" "$HM" && [ "$(data_status)" = " M workspaces/notes/b/TODO.md" ]; then
  ok "ctx-save commits only bound topic and stamps updated"; else bad "ctx-save scope rc=$rc files=[$files] [$(data_status)] $out"; fi
if [ -n "$line_save" ] && [ -n "$line_warn" ] && [ "$line_save" -lt "$line_warn" ] \
   && grep -q 'Ignore if this session did not edit them' <<<"$out" && grep -qE '^ +M b/TODO.md$' <<<"$out"; then
  ok "warns about unsaved changes in sibling topics after commit"; else bad "sibling topic warn $out"; fi

out=$(ag sid-b "$N" ctx-save "msg b"); rc=$?
echo a2 >> "$W/notes/main/TODO.md"
out2=$(ag sid-a "$N" ctx-save "msg a2"); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ "$(last_msg)" = "notes/main: msg a2" ] && ! grep -q 'other topics' <<<"$out2" \
   && [ -z "$(data_status)" ]; then
  ok "omits sibling warning when other topics are clean"; else bad "no warn rc=$rc/$rc2 $out2"; fi

echo b2 >> "$W/notes/b/TODO.md"
out=$(r "$N" ctx-save "msg b2" --topic b); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/b: msg b2" ] && [ -z "$(data_status)" ]; then
  ok "ctx-save accepts --topic after commit message"; else bad "ctx-save --topic rc=$rc $out"; fi

echo b3 >> "$W/notes/b/TODO.md"
before=$(data_head)
out=$(ag sid-b "$N" ctx-save --topic main "wrong"); rc=$?
if [ $rc -ne 0 ] && [ "$(data_head)" = "$before" ] && [ "$(data_status)" = " M workspaces/notes/b/TODO.md" ]; then
  ok "ctx-save does not commit on topic mismatch"; else bad "mismatch save rc=$rc $out"; fi
git -C "$Z_AGENT_CONTEXT" checkout -q -- workspaces/notes/b/TODO.md

# Lessons and workspace in non-git dir
LN=$W/notes/_lessons; mkdir -p "$LN"
printf -- '---\nid: L1\napplies_if:\n  - tree_has: tools/gen.py\n---\n# n-tree\n\nx\n' > "$LN/L1-t.md"
printf -- '---\nid: L2\napplies_if: always\n---\n# n-always\n\ny\n' > "$LN/L2-a.md"
out=$(r "$N" ctx-workspace); rc=$?
if [ $rc -eq 0 ] && grep -q '^--- workspace AGENTS.md' <<<"$out" && grep -qx '# notes' <<<"$out" \
   && grep -q "^Shared guidelines for this directory's workspace" <<<"$out" \
   && grep -q '^### L1 n-tree · unverified (not a git directory)$' <<<"$out" && grep -q '^### L2 n-always · applies$' <<<"$out"; then
  ok "ctx-workspace runs without topic and marks non-git tree conditions unverified"; else bad "ctx-workspace rc=$rc $out"; fi
out=$(ag sid-b "$N" ctx-workspace --topic main); rc=$?
if [ $rc -ne 0 ] && grep -q 'is bound to topic' <<<"$out"; then
  ok "ctx-workspace verifies explicit --topic"; else bad "ctx-workspace --topic rc=$rc $out"; fi
out=$(r "$N" ctx-lessons --topic b); rc=$?
if [ $rc -eq 0 ] && grep -q '^### L1 n-tree · unverified (not a git directory)$' <<<"$out"; then
  ok "ctx-lessons"; else bad "ctx-lessons rc=$rc $out"; fi
out=$(r "$N" ctx-save --lesson L1-t.md "add L1"); rc=$?
files=$(git -C "$Z_AGENT_CONTEXT" show --name-only --format= HEAD)
if [ $rc -eq 0 ] && [ "$(last_msg)" = "notes/lessons: add L1" ] && [ "$files" = "workspaces/notes/_lessons/L1-t.md" ]; then
  ok "ctx-save --lesson commits at workspace level without topic"; else bad "ctx-save --lesson rc=$rc files=[$files] $out"; fi
rm -f "$LN/L2-a.md"

# ctx-promote
out=$(ag sid-b "$N" ctx-promote); rc=$?
if [ $rc -eq 0 ] && grep -qx 'tier: full' "$HB" && [ -d "$W/notes/b/01_research" ] \
   && [ "$(last_msg)" = "notes/b: promote to full tier" ]; then
  ok "ctx-promote targets bound topic"; else bad "ctx-promote rc=$rc $out"; fi
out=$(r "$N" ctx-promote --topic main); rc=$?
if [ $rc -eq 0 ] && grep -qx 'tier: full' "$HM" && [ "$(last_msg)" = "notes/main: promote to full tier" ]; then
  ok "ctx-promote targets explicit --topic"; else bad "ctx-promote --topic rc=$rc $out"; fi

# Git checkout dir mode
P=$HOME/dev/proj
git init -q -b main "$P"
mkdir -p "$P/tools" "$P/src"; echo x > "$P/tools/gen.py"
git -C "$P" add -A && git -C "$P" commit -q -m init
on "$P/src"
LP=$W/dev-proj/_lessons; mkdir -p "$LP"
printf -- '---\nid: G1\napplies_if:\n  - tree_has: tools/gen.py\n---\n# g-has\n\nx\n' > "$LP/G1.md"
printf -- '---\nid: G2\napplies_if:\n  - tree_has: no/such\n---\n# g-gone\n\nx\n' > "$LP/G2.md"
out=$(r "$P/src" ctx-lessons); rc=$?
if [ $rc -eq 0 ] && grep -q '^### G1 g-has · applies$' <<<"$out" && grep -q '^- G2 g-gone (false' <<<"$out"; then
  ok "git dir evaluates tree conditions against HEAD"; else bad "git dir lessons rc=$rc $out"; fi
out=$(r "$P/src" ctx-status); rc=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = main ] && grep -qxF "context   : $W/dev-proj/main" <<<"$out" \
   && grep -qxF '[-] changed files >= 10 : -   (skipped in dir mode)' <<<"$out" \
   && grep -A1 -x -- '--- Cleanup candidates (fully merged into main) ---' <<<"$out" | grep -qx '  (skipped in dir mode)' \
   && grep -A1 '^--- Expired lesson candidates' <<<"$out" | grep -q 'G2 g-gone'; then
  ok "git dir ctx-status"; else bad "git dir ctx-status rc=$rc $out"; fi

git -C "$P" worktree add -q -b wt-x "$S/wt/wt-x" main
(cd "$S/wt/wt-x" && "$BIN/ctx-init" >/dev/null 2>&1)
bind "$W/dev-proj/main/HANDOFF.md" sid-p
out=$(r "$P" ctx-status --topic wt-x); rc=$?
if [ $rc -ne 0 ] && grep -q 'is a worktree context' <<<"$out"; then
  ok "rejects worktree context name as --topic"; else bad "worktree name --topic rc=$rc $out"; fi
a=$(r "$S/wt/wt-x" ctx-status); rca=$?
b=$(ag sid-p "$S/wt/wt-x" ctx-status); rcb=$?
if [ $rca -eq 0 ] && [ $rcb -eq 0 ] && [ "$a" = "$b" ] && grep -qx 'branch_dir: wt-x' <<<"$a" && ! grep -q '^topic' <<<"$a"; then
  ok "worktree ignores session ID env var"; else bad "worktree sid rc=$rca/$rcb $a $b"; fi
out=$(r "$S/wt/wt-x" ctx-status --topic main); rc=$?
if [ $rc -ne 0 ] && grep -q 'worktrees do not use topics' <<<"$out"; then
  ok "rejects --topic inside worktree"; else bad "worktree --topic rc=$rc $out"; fi
echo wip >> "$W/dev-proj/main/TODO.md"
echo w >> "$W/dev-proj/wt-x/TODO.md"
out=$(ag sid-p "$S/wt/wt-x" ctx-save "wt save"); rc=$?
if [ $rc -eq 0 ] && [ "$(last_msg)" = "dev-proj/wt-x: wt save" ] && ! grep -q 'other topics' <<<"$out" \
   && grep -q 'workspaces/dev-proj/main/TODO.md' <<<"$(data_status)"; then
  ok "worktree ctx-save does not warn about dir-mode topics"; else bad "worktree ctx-save rc=$rc $out"; fi

on "$P" --topic bom-topic
HBOM="$W/dev-proj/bom-topic/HANDOFF.md"
python3 - "$HBOM" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    s = f.read()
s = s.replace("sessions: []\n", "sessions: # managed\n  - sid-bom-1\n", 1)
with open(p, "wb") as f:
    f.write(b"\xef\xbb\xbf" + s.encode("utf-8"))
PY
out=$(ag sid-bom-1 "$P" ctx-status); rc=$?
sess_out=$(ag sid-bom-1 "$P" ctx-session --topic bom-topic sid-bom-2); sess_rc=$?
out2=$(ag sid-bom-2 "$P" ctx-status); rc2=$?
same_kind=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import _ctx_core; p = _ctx_core.load_paths(quiet_overrides=True); print(_ctx_core.same_name_kind(sys.argv[2], p.data, sys.argv[3]))' "$BIN" "$W/dev-proj/bom-topic" "$P" 2>/dev/null)
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = bom-topic ] && grep -qx 'tier      : lite' <<<"$out" \
   && grep -qxF '[ ] sessions >= 3       : 1' <<<"$out" \
   && [ $sess_rc -eq 0 ] && [ $rc2 -eq 0 ] && grep -qxF '[ ] sessions >= 3       : 2' <<<"$out2" \
   && [ "$same_kind" = topic ]; then
  ok "dir-mode BOM topic with commented sessions resolves across ctx_topic, ctx-status, ctx-session, and ctx_same_name"
else
  bad "dir-mode BOM topic rc=$rc/$sess_rc/$rc2 kind=[$same_kind] out=[$out] sess=[$sess_out]"
fi

# Normalized --topic resolution across ctx-* commands
on "$N" --topic 't/nodelete'
HTN="$W/notes/t-nodelete/HANDOFF.md"
bind "$HTN" sid-tn
data_commit norm-topic
out=$(r "$N" ctx-status --topic 't/nodelete'); rc=$?
out2=$(ag sid-tn "$N" ctx-status --topic 't / nodelete'); rc2=$?
out3=$(ag sid-a "$N" ctx-status --topic 't/nodelete'); rc3=$?
if [ $rc -eq 0 ] && [ "$(topic_of "$out")" = t-nodelete ] \
   && [ $rc2 -eq 0 ] && [ "$(topic_of "$out2")" = t-nodelete ] \
   && [ $rc3 -ne 0 ] && grep -q 'is bound to topic main, but --topic t-nodelete was passed' <<<"$out3"; then
  ok "ctx-status normalizes --topic and cross-checks session binding"
else
  bad "norm status rc=$rc/$rc2/$rc3 out=[$out] out2=[$out2] out3=[$out3]"
fi
echo note >> "$W/notes/t-nodelete/TODO.md"
out=$(ag sid-tn "$N" ctx-save --topic 't/nodelete' "norm save"); rc=$?
save_msg=$(last_msg)
out_w=$(ag sid-tn "$N" ctx-workspace --topic 't/nodelete'); rc_w=$?
out_l=$(ag sid-tn "$N" ctx-lessons --topic 't/nodelete'); rc_l=$?
out_b=$(ag sid-tn "$N" ctx-backlog --topic 't / nodelete'); rc_b=$?
out_d=$(ag sid-tn "$N" ctx-decide --topic 't/nodelete'); rc_d=$?
out_p=$(ag sid-tn "$N" ctx-promote --topic 't/nodelete'); rc_p=$?
prom_msg=$(last_msg)
if [ $rc -eq 0 ] && [ "$save_msg" = "notes/t-nodelete: norm save" ] \
   && [ $rc_w -eq 0 ] && [ $rc_l -eq 0 ] && [ $rc_b -eq 0 ] && [ $rc_d -eq 0 ] && [ $rc_p -eq 0 ] \
   && [ "$prom_msg" = "notes/t-nodelete: promote to full tier" ] \
   && grep -qx 'tier: full' "$HTN" && [ -z "$(data_status)" ]; then
  ok "ctx-save, ctx-workspace, ctx-lessons, ctx-backlog, ctx-decide, and ctx-promote normalize --topic"
else
  bad "norm cmds rc=$rc/$rc_w/$rc_l/$rc_b/$rc_d/$rc_p save=[$save_msg] prom=[$prom_msg] out=[$out] b=[$out_b] p=[$out_p] [$(data_status)]"
fi
out=$(r "$S/wt/wt-x" ctx-status --topic 't/nodelete'); rc=$?
if [ $rc -ne 0 ] && grep -q 'worktrees do not use topics' <<<"$out"; then
  ok "worktree rejects slash --topic before normalization"; else bad "wt slash --topic rc=$rc $out"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
