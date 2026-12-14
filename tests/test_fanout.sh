#!/usr/bin/env bash
# Test bin/z-fanout (issue and task parsing, branch validation, fanout.d/*.py
# drop-in hooks, prompt rendering, and mock herdr/orca launch).
#
# Usage  tests/test_fanout.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
SRC="$(cd "$BIN/.." && pwd -P)"
FANOUT="$BIN/z-fanout"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
export HOME=$S/home
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME"
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
has() { case "$2" in *"$1"*) return 0 ;; esac; return 1; }

R=$S/repo
git init -q -b main "$R"
git -C "$R" commit -q --allow-empty -m init

STUBS=$S/stubs
mkdir -p "$STUBS"
for tool in bash env dirname git sed cat chmod mkdir rm mv; do
  p=$(command -v "$tool" 2>/dev/null || true)
  [ -n "$p" ] && ln -sf "$p" "$STUBS/$tool"
done
# Wrap real python3 binary so pyenv/venv shims still work under env -i.
real_py=$(python3 -c 'import sys; print(sys.executable)')
printf '#!/bin/sh\nexec "%s" "$@"\n' "$real_py" > "$STUBS/python3"
chmod +x "$STUBS/python3"
# Fallback jq shim so the test runs on hosts without jq installed.
if p=$(command -v jq 2>/dev/null); then
  ln -sf "$p" "$STUBS/jq"
else
  cat >"$STUBS/jq" <<'EOF'
#!/usr/bin/env python3
import json, sys
expr = sys.argv[-1].split("//")[0].strip().lstrip(".")
data = json.load(sys.stdin)
for key in expr.split("."):
    data = data.get(key) if isinstance(data, dict) else None
if data is not None:
    print(data)
EOF
  chmod +x "$STUBS/jq"
fi

make_agent() {
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUBS/$1"
  chmod +x "$STUBS/$1"
}

run_fanout() {
  (
    cd "$R" && env -i HOME="$HOME" PATH="$STUBS" GIT_CONFIG_NOSYSTEM=1 \
      HERDR_ENV="${T_HERDR_ENV:-1}" \
      HERDR_WORKSPACE_ID="${T_HERDR_WS-ws-main}" \
      ORCA_WORKTREE_ID="${T_ORCA_WT:-}" \
      ORCA_CLI_COMMAND="${T_ORCA_CMD:-}" \
      CLAUDE_CODE_SESSION_ID="${T_CLAUDE_SID:-}" \
      CODEX_THREAD_ID="${T_CODEX_SID:-}" \
      ANTIGRAVITY_CONVERSATION_ID="${T_AGY_SID:-}" \
      Z_FANOUT_EXT_DIR="${T_EXT_DIR:-$S/no-ext}" \
      "$FANOUT" "$@"
  )
}

make_agent claude
out=$(run_fanout --issue "https://github.com/org/repo/issues/42" --branch "zw/fix-cache-i42" --title "Fix cache" --dry-run 2>&1); rc=$?
if [ $rc -eq 0 ] && has "mux=herdr base=main branch=zw/fix-cache-i42 agent=claude trailer=Fixes #42" "$out" \
   && has "dry-run, nothing created" "$out"; then
  ok "GitHub issue dry-run picks claude and Fixes trailer"
else
  bad "GitHub dry-run rc=$rc out=[$out]"
fi

rm -f "$STUBS/claude"
make_agent codex
out=$(run_fanout --task "Add retry tests" --branch "zw/retry-tests" --title "Retry tests" --dry-run 2>&1); rc=$?
if [ $rc -eq 0 ] && has "mux=herdr base=main branch=zw/retry-tests agent=codex trailer=none" "$out"; then
  ok "text task dry-run falls back to codex with no trailer"
else
  bad "text fallback rc=$rc out=[$out]"
fi

out=$(T_AGY_SID=a-1 run_fanout --task "No agy" --branch "zw/no-agy" --title "No agy" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "parent agent CLI not found on PATH: agy" "$out"; then
  ok "stops instead of picking another agent when the parent CLI is missing"
else
  bad "missing parent CLI rc=$rc out=[$out]"
fi

make_agent claude
make_agent agy
out=$(T_CLAUDE_SID=c-1 run_fanout --task "Parent" --branch "zw/parent" --title "Parent" --dry-run 2>&1); rc1=$?
out2=$(T_CODEX_SID=x-1 run_fanout --task "Parent" --branch "zw/parent" --title "Parent" --dry-run 2>&1); rc2=$?
out3=$(T_AGY_SID=a-1 run_fanout --task "Parent" --branch "zw/parent" --title "Parent" --dry-run 2>&1); rc3=$?
if [ "$rc1$rc2$rc3" = 000 ] && has "agent=claude " "$out" && has "agent=codex " "$out2" && has "agent=agy " "$out3"; then
  ok "picks the parent session's CLI over the fallback order"
else
  bad "parent CLI rc=$rc1/$rc2/$rc3 out=[$out] out2=[$out2] out3=[$out3]"
fi

out=$(T_CLAUDE_SID=c-1 T_AGY_SID=a-1 run_fanout --task "Two" --branch "zw/two" --title "Two" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "several session IDs are set: CLAUDE_CODE_SESSION_ID, ANTIGRAVITY_CONVERSATION_ID" "$out"; then
  ok "stops when several parent session IDs are set"
else
  bad "several parents rc=$rc out=[$out]"
fi
rm -f "$STUBS/claude" "$STUBS/agy"

EXT=$S/ext
mkdir -p "$EXT" "$EXT/05-dir.py"
cat >"$EXT/10-miss.py" <<'EOF'
ISSUE_RESOLVERS = [lambda url: None]
AGENT_SELECTORS = [lambda: None]
EOF
cat >"$EXT/20-custom.py" <<'EOF'
import re

def ext_custom_issue(url):
    m = re.search(r"tracker\.example\.com/T-([0-9]+)", url)
    if not m:
        return None
    n = m.group(1)
    return {"num": n, "suffix": "t", "trailer": "Closes T-" + n, "fetch": "custom-cli view T-" + n}

ISSUE_RESOLVERS = [ext_custom_issue]
AGENT_SELECTORS = [lambda: ["custom-agent", "--auto"]]
EOF
out=$(T_EXT_DIR="$EXT" T_CODEX_SID=x-1 run_fanout --issue "https://tracker.example.com/T-99" --branch "zw/custom-fix-t99" --title "Custom ticket" --dry-run 2>&1); rc=$?
if [ $rc -eq 0 ] && has "branch=zw/custom-fix-t99 agent=custom-agent trailer=Closes T-99" "$out"; then
  ok "Z_FANOUT_EXT_DIR chains multiple drop-in resolvers and agent selectors, which override the parent CLI"
else
  bad "ext dry-run rc=$rc out=[$out]"
fi

mkdir -p "$HOME/.config/z-agent/fanout.d"
cp "$EXT/20-custom.py" "$HOME/.config/z-agent/fanout.d/20-custom.py"
out=$(cd "$R" && env -i HOME="$HOME" PATH="$STUBS" HERDR_ENV=1 \
  "$FANOUT" --issue "https://tracker.example.com/T-7" --branch "zw/default-dir-t7" --title "Default dir" --dry-run 2>&1); rc=$?
if [ $rc -eq 0 ] && has "branch=zw/default-dir-t7 agent=custom-agent trailer=Closes T-7" "$out"; then
  ok "loads extensions from ~/.config/z-agent/fanout.d by default"
else
  bad "default fanout.d rc=$rc out=[$out]"
fi
rm -rf "$HOME/.config/z-agent/fanout.d"

WT_ROOT=$S/worktrees
LAUNCH_LOG=$S/launch.log
mkdir -p "$WT_ROOT"
cat >"$STUBS/herdr" <<EOF
#!/usr/bin/env bash
set -euo pipefail
case "\$1 \$2" in
  "worktree list")
    printf '{"result":{"source":{"source_workspace_id":"ws-src"}}}\n'
    ;;
  "worktree create")
    branch="" base=""
    shift 2
    while [ \$# -gt 0 ]; do
      case "\$1" in
        --branch) branch="\$2"; shift 2 ;;
        --base) base="\$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    wt="$WT_ROOT/\${branch//\//-}"
    git -C "$R" worktree add -q -b "\$branch" "\$wt" "\$base"
    printf '{"result":{"worktree":{"path":"%s"},"root_pane":{"pane_id":"pane-1"}}}\n' "\$wt"
    ;;
  "pane run")
    printf '%s\n' "\$4" > "$LAUNCH_LOG"
    printf '{"ok":true}\n'
    ;;
  *)
    echo "unexpected herdr call: \$*" >&2
    exit 1
    ;;
esac
EOF
chmod +x "$STUBS/herdr"

out=$(run_fanout --task "Keep {TITLE} and {WT} literal & intact" --branch "zw/text-launch" --title "Text launch" 2>&1); rc=$?
wt1="$WT_ROOT/zw-text-launch"
pf1=$(git -C "$wt1" rev-parse --absolute-git-dir 2>/dev/null)/fix-fanout-prompt.md
p1=$(cat "$pf1" 2>/dev/null || true)
launch1=$(cat "$LAUNCH_LOG" 2>/dev/null || true)
if [ $rc -eq 0 ] && [ -d "$wt1" ] && [ -z "$(git -C "$wt1" status --porcelain)" ] \
   && [ -f "$pf1" ] \
   && has "Issue: Text task (Text launch)" "$p1" \
   && has "Branch: zw/text-launch (based on local main, no upstream)" "$p1" \
   && has "No linked issue, so do not add a bug trailer." "$p1" \
   && has "## Task core" "$p1" \
   && has "## Original Task" "$p1" \
   && has "Keep {TITLE} and {WT} literal & intact" "$p1" \
   && has "codex" "$launch1" && has "$pf1" "$launch1"; then
  ok "text-mode launch writes rendered prompt in git dir and keeps task braces literal"
else
  bad "text launch rc=$rc out=[$out] launch=[$launch1]"
fi

make_agent agy
out=$(T_AGY_SID=a-1 run_fanout --task "Agy" --branch "zw/agy-launch" --title "Agy" 2>&1); rc=$?
launch=$(cat "$LAUNCH_LOG" 2>/dev/null || true)
if [ $rc -eq 0 ] && has "'agy' '--dangerously-skip-permissions' '--prompt-interactive' 'Instructions from" "$launch"; then
  ok "agy parent launches agy with an interactive first prompt"
else
  bad "agy launch rc=$rc out=[$out] launch=[$launch]"
fi
rm -f "$STUBS/agy"

out=$(run_fanout --issue "https://github.com/org/repo/issues/12#issuecomment-3" --task "Focus on parser only" --branch "zw/parser-fix-i12" --title "Fix {BASE} & {WT} handling" 2>&1); rc=$?
wt2="$WT_ROOT/zw-parser-fix-i12"
pf2=$(git -C "$wt2" rev-parse --absolute-git-dir 2>/dev/null)/fix-fanout-prompt.md
p2=$(cat "$pf2" 2>/dev/null || true)
if [ $rc -eq 0 ] && [ -f "$pf2" ] \
   && has "Issue: https://github.com/org/repo/issues/12#issuecomment-3 (Fix {BASE} & {WT} handling)" "$p2" \
   && has 'Use `Fixes #12` as the commit trailer.' "$p2" \
   && has "## Additional User Instructions" "$p2" \
   && has "Focus on parser only" "$p2"; then
  ok "issue plus task keeps title placeholders literal and appends Additional User Instructions"
else
  bad "issue+task launch rc=$rc out=[$out]"
fi

# herdr auto-opens primary checkout when source_workspace_id is empty.
cat >"$STUBS/herdr" <<EOF
#!/usr/bin/env bash
set -euo pipefail
case "\$1 \$2" in
  "worktree list")
    printf '{"result":{"source":{"source_checkout_path":"%s"}}}\n' "$R"
    ;;
  "workspace create")
    printf '{"result":{"workspace":{"workspace_id":"ws-opened"}}}\n'
    ;;
  "worktree create")
    branch="" base=""
    shift 2
    while [ \$# -gt 0 ]; do
      case "\$1" in
        --branch) branch="\$2"; shift 2 ;;
        --base) base="\$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    wt="$WT_ROOT/\${branch//\//-}"
    git -C "$R" worktree add -q -b "\$branch" "\$wt" "\$base"
    printf '{"result":{"worktree":{"path":"%s"},"root_pane":{"pane_id":"pane-2"}}}\n' "\$wt"
    ;;
  "pane run")
    printf '%s\n' "\$4" > "$LAUNCH_LOG"
    printf '{"ok":true}\n'
    ;;
  *)
    exit 1
    ;;
esac
EOF
chmod +x "$STUBS/herdr"
out=$(run_fanout --task "Auto open" --branch "zw/auto-open" --title "Auto open" 2>&1); rc=$?
if [ $rc -eq 0 ] && has "opening $R in herdr to hold the child" "$out" && [ -d "$WT_ROOT/zw-auto-open" ]; then
  ok "herdr backend opens closed primary checkout workspace before creating child"
else
  bad "herdr auto-open rc=$rc out=[$out]"
fi

out=$(T_HERDR_WS="" run_fanout --task "Missing ws" --branch "zw/no-ws" --title "Missing ws" 2>&1); rc=$?
if [ $rc -ne 0 ] && has "HERDR_WORKSPACE_ID is not set" "$out"; then
  ok "herdr backend fails cleanly when HERDR_WORKSPACE_ID is empty"
else
  bad "herdr missing ws rc=$rc out=[$out]"
fi

# Orca backend with ORCA_CLI_COMMAND path containing spaces.
ORCA_DIR="$S/orca bin"
ORCA_LOG="$S/orca.log"
mkdir -p "$ORCA_DIR"
cat >"$ORCA_DIR/orca-cli" <<EOF
#!/usr/bin/env bash
set -euo pipefail
case "\$1 \$2" in
  "worktree create")
    branch="" base=""
    shift 2
    while [ \$# -gt 0 ]; do
      case "\$1" in
        --branch) branch="\$2"; shift 2 ;;
        --base-branch) base="\$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    wt="$WT_ROOT/\${branch//\//-}"
    git -C "$R" worktree add -q -b "\$branch" "\$wt" "\$base"
    printf '{"result":{"worktree":{"path":"%s","parentWorktreeId":"parent-1"}}}\n' "\$wt"
    ;;
  "terminal create")
    printf '%s\n' "\$*" > "$ORCA_LOG"
    printf '{"ok":true}\n'
    ;;
  *)
    exit 1
    ;;
esac
EOF
chmod +x "$ORCA_DIR/orca-cli"
out=$(T_HERDR_ENV=0 T_ORCA_WT=wt-1 T_ORCA_CMD="$ORCA_DIR/orca-cli" \
  run_fanout --task "Orca test" --branch "zw/orca-test" --title "Orca test" 2>&1); rc=$?
if [ $rc -eq 0 ] && has "mux=orca" "$out" && [ -d "$WT_ROOT/zw-orca-test" ] \
   && has "fix-fanout-prompt.md" "$(cat "$ORCA_LOG" 2>/dev/null || true)"; then
  ok "orca backend handles spaced ORCA_CLI_COMMAND and launches child"
else
  bad "orca launch rc=$rc out=[$out]"
fi

out=$(run_fanout --issue "https://notgithub.com/org/repo/issues/42" --branch "zw/bad-gh-i42" --title "Bad" --dry-run 2>&1); rc1=$?
out2=$(run_fanout --issue "https://github.com/org/repo/issues/42foo" --branch "zw/bad-gh-i42" --title "Bad" --dry-run 2>&1); rc2=$?
if [ $rc1 -ne 0 ] && has "unsupported issue link" "$out" && [ $rc2 -ne 0 ] && has "unsupported issue link" "$out2"; then
  ok "rejects spoofed host and trailing-garbage GitHub issue URLs"
else
  bad "tight github url rc=$rc1/$rc2 out=[$out] out2=[$out2]"
fi

EXT_BAD=$S/ext_bad
mkdir -p "$EXT_BAD"
cat >"$EXT_BAD/10-nofetch.py" <<'EOF'
ISSUE_RESOLVERS = [lambda url: {"num": "1", "suffix": "x", "trailer": "", "fetch": ""}]
EOF
out=$(T_EXT_DIR="$EXT_BAD" run_fanout --issue "custom://1" --branch "zw/no-fetch-x1" --title "No fetch" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "issue resolver did not set fetch" "$out"; then
  ok "rejects custom resolver that omits fetch"
else
  bad "resolver missing fetch rc=$rc out=[$out]"
fi

out=$(run_fanout --issue "https://unknown.example.com/123" --branch "zw/bad-123" --title "Bad" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "unsupported issue link" "$out"; then
  ok "rejects unsupported issue links"
else
  bad "unsupported link rc=$rc out=[$out]"
fi

out=$(run_fanout --issue "https://github.com/org/repo/issues/42" --branch "zw/missing-suffix" --title "Bad" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "branch must look like zw/<kebab-slug>-i42" "$out"; then
  ok "rejects branch missing required issue suffix"
else
  bad "bad suffix rc=$rc out=[$out]"
fi

out=$(run_fanout --task "Dup" --branch "zw/text-launch" --title "Dup" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "branch already exists" "$out"; then
  ok "rejects an existing local branch"
else
  bad "existing branch rc=$rc out=[$out]"
fi

out=$(T_HERDR_ENV=0 run_fanout --task "No mux" --branch "zw/no-mux" --title "No mux" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "not running inside herdr or orca" "$out"; then
  ok "rejects runs outside herdr or orca"
else
  bad "no mux rc=$rc out=[$out]"
fi

rm -f "$STUBS/codex"
out=$(run_fanout --task "No agent" --branch "zw/no-agent" --title "No agent" --dry-run 2>&1); rc=$?
if [ $rc -ne 0 ] && has "no agent found" "$out"; then
  ok "rejects runs with no installed agent"
else
  bad "no agent rc=$rc out=[$out]"
fi

out=$(run_fanout --issue 2>&1); rc=$?
if [ $rc -eq 2 ] && has "usage: z-fanout" "$out"; then
  ok "exits 2 cleanly when a flag value is missing"
else
  bad "missing flag value rc=$rc out=[$out]"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
