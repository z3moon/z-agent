#!/usr/bin/env bash
# Test the PreToolUse publish guard: ctx-hook <tool> publish decisions, publish.d drop-ins,
# publish_confirm values, and PreToolUse install, removal, and uninstall in ctx-install.
#
# Usage  tests/test_publish.sh
set -u
BIN="${BIN:-$(cd "$(dirname "$(readlink -f "$0")")/../bin" && pwd)}"
SRC="$(cd "$BIN/.." && pwd -P)"
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
unset ANTIGRAVITY_CONVERSATION_ID CODEX_THREAD_ID CLAUDE_CODE_SESSION_ID
unset Z_AGENT_CONTEXT Z_AGENT_STRATEGY Z_AGENT_CONFIG
export HOME=$S/home
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }

C=$S/code
mkdir -p "$C" "$HOME"
cp -R "$SRC/bin" "$SRC/rules" "$SRC/skills" "$C/"
CFG=$HOME/.config/z-agent/config.json
PD=$HOME/.config/z-agent/publish.d
LOG=$HOME/.local/state/z-agent/hook.log
mkdir -p "$PD"

setcfg() { printf '{"publish_confirm": "%s"}\n' "$1" >"$CFG"; }
ag() {
  python3 -c 'import json, sys; print(json.dumps({"conversationId": "c1", "toolCall": {"name": sys.argv[1], "args": json.loads(sys.argv[2])}}))' "$1" "$2"
}
cl() { python3 -c 'import json, sys; print(json.dumps({"session_id": "s1", "tool_name": sys.argv[1], "tool_input": json.loads(sys.argv[2])}))' "$1" "$2"; }
hk() { out=$(printf '%s' "$2" | "$C/bin/ctx-hook" "$1" publish 2>"$S/err"); rc=$?; }
# Print decision<TAB>reason for Antigravity output, or permissionDecision<TAB>reason for Claude.
dec() {
  python3 -c '
import json, sys
d = json.loads(sys.stdin.read())
h = d.get("hookSpecificOutput")
if h:
    assert set(h) == {"hookEventName", "permissionDecision", "permissionDecisionReason"} and h["hookEventName"] == "PreToolUse"
    print(h["permissionDecision"] + "\t" + h["permissionDecisionReason"].replace("\n", "|"))
else:
    assert set(d) == {"decision", "reason"}
    print(d["decision"] + "\t" + d["reason"].replace("\n", "|"))' <<<"$1"
}

# 1. Default off and a missing config make no decision and leave no log line.
rm -f "$CFG"
hk antigravity "$(ag run_command '{"CommandLine": "git push origin main"}')"; o1=$out; r1=$rc
printf '{"reply_language": "auto"}\n' >"$CFG"
hk claude "$(cl Bash '{"command": "git push"}')"; o2=$out; r2=$rc
setcfg off
hk antigravity "$(ag run_command '{"CommandLine": "git push"}')"; o3=$out; r3=$rc
if [ $r1$r2$r3 = 000 ] && [ -z "$o1$o2$o3" ] && [ ! -e "$LOG" ]; then
  ok "missing config, missing key, and off make no decision without logging"
else
  bad "off rc=$r1$r2$r3 out=[$o1|$o2|$o3] log=$(cat "$LOG" 2>/dev/null)"
fi

# 2. Built-in shell targets, matched anywhere in the command.
setcfg force_ask
good=1
for cmd in 'git push origin x' 'cd /r && bash -c "git -C repo push"' 'git --no-pager push -f' \
           'git -C "my repo" push' 'git -c user.name="A B" push' 'git --git-dir /x push' 'git send-email p.patch' \
           'gh pr create --fill' 'gh issue comment 5 --body hi' 'gh release create v1' 'gh repo create o/r' \
           'gh api repos/o/r/issues -f title=x' 'gh api -X POST repos/o/r/pulls/1/comments'; do
  hk antigravity "$(ag run_command "$(python3 -c 'import json, sys; print(json.dumps({"CommandLine": sys.argv[1]}))' "$cmd")")"
  d=$(dec "$out" 2>/dev/null)
  [ $rc -eq 0 ] && [ "${d%%$'\t'*}" = force_ask ] && case "$d" in *"Shell command:|$cmd") ;; *) false ;; esac || { good=0; echo "  miss [$cmd] -> [$out]"; }
done
[ $good -eq 1 ] && ok "force_ask returns the full command for git push and gh writes, including wrapped ones" \
  || bad "built-in shell targets"

# 3. Non-targets print nothing, never {} (which Antigravity treats as deny).
good=1
for args in '{"CommandLine": "git commit -m \"push fix\""}' '{"CommandLine": "gh pr view 3"}' \
            '{"CommandLine": "git log --oneline"}' '{"CommandLine": "gh release list"}' \
            '{"CommandLine": "gh api repos/o/r/pulls"}'; do
  hk antigravity "$(ag run_command "$args")"; [ $rc -eq 0 ] && [ -z "$out" ] || { good=0; echo "  [$args] -> [$out]"; }
done
hk antigravity "$(ag view_file '{"AbsolutePath": "/x"}')"; [ -z "$out" ] || good=0
hk antigravity "$(ag call_mcp_tool '{"ServerName": "tracker", "ToolName": "create_comment", "Arguments": {}}')"; [ -z "$out" ] || good=0
hk antigravity 'not json'; [ $rc -eq 0 ] && [ -z "$out" ] || good=0
hk claude "$(cl Read '{"file_path": "/x"}')"; [ -z "$out" ] || good=0
[ $good -eq 1 ] && ok "non-targets, unlisted MCP tools, and bad input print nothing" || bad "non-target output"

# 4. Drop-in lists add shell and MCP targets for Antigravity and Claude.
cat >"$PD/corp.json" <<'EOF'
{"commands": ["\\brepo\\s+upload\\b"], "mcp": [{"server": "tracker", "tool": "create_.*|update_issue"}]}
EOF
setcfg ask
hk antigravity "$(ag call_mcp_tool '{"ServerName": "tracker", "ToolName": "create_comment", "Arguments": {"id": 7, "body": "한글 본문"}}')"
d1=$(dec "$out")
hk antigravity "$(ag call_mcp_tool '{"ServerName": "tracker", "ToolName": "get_issue", "Arguments": {"id": 7}}')"; o2=$out
hk antigravity "$(ag call_mcp_tool '{"ServerName": "tracker2", "ToolName": "create_comment", "Arguments": {}}')"; o3=$out
hk antigravity "$(ag run_command '{"CommandLine": "repo upload --cbr ."}')"; d4=$(dec "$out")
hk claude "$(cl mcp__tracker__update_issue '{"id": 2, "status": "FIXED"}')"; d5=$(dec "$out")
hk claude "$(cl Bash '{"command": "git push"}')"; d6=$(dec "$out")
hk codex "$(cl Bash '{"command": "git push"}')"; o7=$out
case "$d1" in "ask	"*"MCP tool tracker / create_comment|Arguments:|"*'"id": 7,|  "body": "한글 본문"'*) c1=1 ;; *) c1=0 ;; esac
case "$d5" in "ask	"*"MCP tool tracker / update_issue|"*'"status": "FIXED"'*) c5=1 ;; *) c5=0 ;; esac
if [ $c1 -eq 1 ] && [ -z "$o2$o3" ] && [ "${d4%%$'\t'*}" = ask ] && [ $c5 -eq 1 ] && [ "${d6%%$'\t'*}" = ask ] && [ -z "$o7" ]; then
  ok "publish.d adds shell and whole-name MCP targets, Claude gets ask, Codex gets no decision"
else
  bad "drop-in d1=[$d1] o2=[$o2] o3=[$o3] d4=[$d4] d5=[$d5] d6=[$d6] o7=[$o7]"
fi

# 5. Claude maps force_ask to ask, since it has no force_ask.
setcfg force_ask
hk claude "$(cl Bash '{"command": "gh pr merge 3"}')"; d=$(dec "$out")
case "$d" in "ask	z-agent publish_confirm=force_ask."*) ok "Claude force_ask becomes ask with the configured value in the reason" ;;
  *) bad "claude force_ask [$out]" ;; esac

# 5b. deny blocks targets for both tools and tells the agent to hand the text to the user.
setcfg deny
hk antigravity "$(ag run_command '{"CommandLine": "gh pr comment 3 --body hi"}')"; d1=$(dec "$out")
hk claude "$(cl mcp__tracker__create_comment '{"body": "x"}')"; d2=$(dec "$out")
hk antigravity "$(ag run_command '{"CommandLine": "ls"}')"; o3=$out
case "$d1" in "deny	z-agent publish_confirm=deny blocked"*"let them run it themselves."*"Shell command:|gh pr comment 3 --body hi") c1=1 ;; *) c1=0 ;; esac
case "$d2" in "deny	"*"MCP tool tracker / create_comment"*) c2=1 ;; *) c2=0 ;; esac
if [ $c1 -eq 1 ] && [ $c2 -eq 1 ] && [ -z "$o3" ] && grep -q ' antigravity publish-deny ' "$LOG"; then
  ok "deny blocks targets for Antigravity and Claude with the full text, and leaves other calls alone"
else
  bad "deny d1=[$d1] d2=[$d2] o3=[$o3]"
fi
out=$("$C/bin/ctx-config" --global --publish-confirm deny 2>&1); rc=$?
[ $rc -eq 0 ] && grep -q '^publish_confirm : deny$' <<<"$out" && ok "ctx-config accepts deny" || bad "ctx-config deny rc=$rc [$out]"

# 6. Invalid value or unreadable config counts as force_ask (D1).
good=1
printf '{"publish_confirm": "yes"}\n' >"$CFG"
hk antigravity "$(ag run_command '{"CommandLine": "git push"}')"; [ "$(dec "$out" | cut -f1)" = force_ask ] || good=0
hk antigravity "$(ag run_command '{"CommandLine": "ls"}')"; [ -z "$out" ] || good=0
printf '{broken' >"$CFG"
hk antigravity "$(ag run_command '{"CommandLine": "git push"}')"; [ "$(dec "$out" | cut -f1)" = force_ask ] || good=0
[ $good -eq 1 ] && ok "invalid or unreadable publish_confirm asks every time, only for targets" || bad "fail-closed config"

# 7. A broken drop-in is skipped by the hook and reported by ctx-install.
setcfg ask
printf '{"commands": ["("]}\n' >"$PD/bad.json"
hk antigravity "$(ag run_command '{"CommandLine": "repo upload"}')"; d=$(dec "$out" | cut -f1)
if [ "$d" = ask ] && grep -q ' antigravity publish-ask parent=- sid=c1 ' "$LOG"; then
  ok "a broken drop-in does not hide the other lists, and asks are logged"
else
  bad "broken drop-in hook d=[$d] log=$(tail -1 "$LOG")"
fi

# 8. ctx-install adds the guard with publishing_approval, removes it without, and keeps user entries.
mkdir -p "$HOME/.gemini/config" "$HOME/.claude" "$HOME/.codex"
cat >"$HOME/.gemini/config/hooks.json" <<'EOF'
{
  "mine": {
    "PreToolUse": [{"matcher": "run_command", "hooks": [{"type": "command", "command": "echo mine"}]}]
  }
}
EOF
cat >"$HOME/.claude/settings.json" <<'EOF'
{
  "hooks": {
    "PreToolUse": [{"matcher": "Edit", "hooks": [{"type": "command", "command": "echo mine"}]}]
  }
}
EOF
cp "$HOME/.gemini/config/hooks.json" "$S/agy.0"; cp "$HOME/.claude/settings.json" "$S/cl.0"
printf '{"publish_confirm": "ask"}\n' >"$CFG"
out=$("$C/bin/ctx-install" 2>&1); rc=$?
agy_pub=$(python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1]))["z-agent-publish"], sort_keys=True))' "$HOME/.gemini/config/hooks.json")
cl_pub=$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))["hooks"]["PreToolUse"]
print(len(d), json.dumps(d[-1], sort_keys=True))' "$HOME/.claude/settings.json")
want_agy='{"PreToolUse": [{"hooks": [{"command": "~/.config/z-agent/.code/bin/ctx-hook antigravity publish", "timeout": 6, "type": "command"}], "matcher": "run_command|call_mcp_tool"}]}'
want_cl='2 {"hooks": [{"command": "~/.config/z-agent/.code/bin/ctx-hook claude publish", "timeout": 6, "type": "command"}], "matcher": "Bash|PowerShell|mcp__.*"}'
if [ $rc -eq 0 ] && [ "$agy_pub" = "$want_agy" ] && [ "$cl_pub" = "$want_cl" ] \
   && ! grep -q PreToolUse "$HOME/.codex/hooks.json" \
   && grep -qx 'FIX  Antigravity: ~/.gemini/config/hooks.json PreToolUse hook added' <<<"$out" \
   && grep -q '^WARN publish.d: bad.json: ' <<<"$out" \
   && grep -qx 'OK   publish.d: 1 command and 1 MCP patterns (~/.config/z-agent/publish.d)' <<<"$out"; then
  ok "install adds the Antigravity and Claude guards beside user entries, none for Codex, and reports drop-ins"
else
  bad "install rc=$rc agy=[$agy_pub] cl=[$cl_pub] out=[$out]"
fi
rm -f "$PD/bad.json"

out=$("$C/bin/ctx-install" 2>&1); rc=$?
"$C/bin/ctx-install" --check >/dev/null 2>&1; rc_chk=$?
if [ $rc -eq 0 ] && [ $rc_chk -eq 0 ] && ! grep -q '^FIX' <<<"$out" && grep -qx 'OK   Claude: ~/.claude/settings.json PreToolUse hook' <<<"$out"; then
  ok "second install and --check leave the guard unchanged"
else
  bad "idempotent rc=$rc chk=$rc_chk out=[$out]"
fi

cp "$HOME/.gemini/config/hooks.json" "$S/agy.1"
out_c=$("$C/bin/ctx-install" --check --without publishing_approval 2>&1); rc_c=$?
cmp -s "$S/agy.1" "$HOME/.gemini/config/hooks.json"; same=$?
out=$("$C/bin/ctx-install" --without publishing_approval 2>&1); rc=$?
if [ $rc_c -eq 1 ] && [ $same -eq 0 ] \
   && grep -qx 'WARN Antigravity: ~/.gemini/config/hooks.json PreToolUse hook should be removed (publishing_approval off)' <<<"$out_c" \
   && [ $rc -eq 0 ] && grep -qx 'FIX  removed Claude: ~/.claude/settings.json PreToolUse hook (publishing_approval off)' <<<"$out" \
   && ! grep -q 'publish' "$HOME/.gemini/config/hooks.json" "$HOME/.claude/settings.json" \
   && grep -q 'echo mine' "$HOME/.claude/settings.json"; then
  ok "turning publishing_approval off removes only the guard, and --check reports it without writing"
else
  bad "without rc_c=$rc_c same=$same rc=$rc out_c=[$out_c] out=[$out]"
fi

"$C/bin/ctx-install" --with publishing_approval >/dev/null 2>&1
out=$("$C/bin/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 0 ] && cmp -s "$S/agy.0" "$HOME/.gemini/config/hooks.json" && cmp -s "$S/cl.0" "$HOME/.claude/settings.json" \
   && [ -f "$CFG" ]; then
  ok "uninstall restores user hook files byte-for-byte and keeps config.json"
else
  bad "uninstall rc=$rc out=[$out] agy=[$(cat "$HOME/.gemini/config/hooks.json")]"
fi

# 9. ctx-install fills missing config keys and keeps user values.
printf '{"publish_confirm": "force_ask"}\n' >"$CFG"
out=$("$C/bin/ctx-install" 2>&1)
got=$(python3 -c 'import json, sys; print(json.dumps(json.load(open(sys.argv[1]))))' "$CFG")
if [ "$got" = '{"publish_confirm": "force_ask", "reply_language": "auto", "context_language": "auto"}' ] \
   && grep -qx 'FIX  config: added defaults for reply_language, context_language (~/.config/z-agent/config.json)' <<<"$out"; then
  ok "install adds missing config defaults without touching user values"
else
  bad "config fill got=[$got] out=[$out]"
fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
