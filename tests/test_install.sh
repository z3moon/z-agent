#!/usr/bin/env bash
# Test ctx-install (tool detection, optional modules, SessionStart and per-turn hooks, byte-exact coexistence,
# uninstall safety, and skill frontmatter policies).
# Runs against a temporary HOME so real tool configs are never touched.
#
# Usage  tests/test_install.sh
set -u
S=$(mktemp -d /tmp/ctxtest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT
if [ -z "${BIN:-}" ]; then
  # Install from a copy so the clone's .strategy link cannot add warnings.
  src="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
  mkdir -p "$S/clone"
  cp -R "$src/bin" "$src/rules" "$src/skills" "$src/prompts" "$S/clone/"
  BIN=$S/clone/bin
fi
RULES="$(cd "$BIN/../rules" && pwd -P)"
# Guard against any test call accidentally writing into the real HOME.
export HOME=$S/nohome
pass=0; fail=0
ok()  { echo "PASS $*"; pass=$((pass+1)); }
bad() { echo "FAIL $*"; fail=$((fail+1)); }
off_mods="agent_strategy.md"
names=$(cd "$RULES" && ls *.md | grep -vxF "$(printf '%s\n' $off_mods README.md)")
SKILLS="$(cd "$BIN/../skills" && pwd -P)"
snames=$(for d in "$SKILLS"/*; do [ -f "$d/SKILL.md" ] && basename "$d"; done)
root=$(cd "$BIN/.." && pwd -P)
first=agent_context.md
sfirst=$(echo "$snames" | head -1)
tools3() { mkdir -p "$1/.gemini/antigravity" "$1/.claude" "$1/.codex"; }
leftover() {
  local d l
  for d in .gemini/config/rules .claude/rules .codex/rules .gemini/config/skills .claude/skills .agents/skills; do
    for l in "$1/$d"/*; do
      [ -L "$l" ] || continue
      case "$(readlink "$l")" in "$1/.config/z-agent/.code/"*|"$2/"*) echo "$l" ;; esac
    done
  done
}
hcmd="~/.config/z-agent/.code/bin/ctx-hook"
hookof() {
  python3 - "$1" "$2" <<'EOF'
import json, sys
tool, path = sys.argv[1:3]
d = json.load(open(path))
hs = d["z-agent"]["SessionStart"] if tool == "antigravity" else [h for g in d["hooks"]["SessionStart"] for h in g["hooks"]]
for h in hs:
    if "ctx-hook" in h["command"]:
        print(h["command"], h["timeout"], h.get("additionalContextLimit", "-"))
EOF
}
turnof() {
  python3 - "$1" "$2" <<'EOF'
import json, sys
tool, path = sys.argv[1:3]
d = json.load(open(path))
hs = d["z-agent-turn"]["PreInvocation"] if tool == "antigravity" else [h for g in d["hooks"]["UserPromptSubmit"] for h in g["hooks"]]
for h in hs:
    if "ctx-hook" in h["command"]:
        print(h["command"], h["timeout"], h.get("additionalContextLimit", "-"))
EOF
}
# True when the second file adds at most two contiguous blocks (one per hook event) and changes nothing else.
inserted_only() {
  python3 - "$1" "$2" <<'EOF'
import difflib, sys
a, b = open(sys.argv[1], "rb").read(), open(sys.argv[2], "rb").read()
ops = [op for op in difflib.SequenceMatcher(None, a, b, autojunk=False).get_opcodes() if op[0] != "equal"]
sys.exit(0 if ops and len(ops) <= 2 and all(op[0] == "insert" for op in ops) else 1)
EOF
}
jset() {
  python3 - "$1" "$2" <<'EOF'
import json, sys
p, expr = sys.argv[1:3]
d = json.load(open(p))
exec(expr)
open(p, "w").write(json.dumps(d, indent=2) + "\n")
EOF
}

# Install for all three detected tools
H=$S/fresh; tools3 "$H"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
good=1
[ "$(readlink "$H/.config/z-agent/.code")" = "$root" ] || good=0
for d in .gemini/config/rules .claude/rules .codex/rules; do
  [ -d "$H/$d" ] && [ ! -L "$H/$d" ] || good=0
  for n in $names; do
    [ "$(readlink "$H/$d/$n")" = "$H/.config/z-agent/.code/rules/$n" ] \
      && [ "$(readlink -f "$H/$d/$n")" = "$RULES/$n" ] || good=0
  done
done
if [ $rc -eq 0 ] && [ $good -eq 1 ]; then ok "installs rules and .code for all three tools"; else bad "three-tool install rc=$rc $out"; fi

good=1
for d in .gemini/config/skills .claude/skills .agents/skills; do
  [ -d "$H/$d" ] && [ ! -L "$H/$d" ] || good=0
  for n in $snames; do
    [ "$(readlink "$H/$d/$n")" = "$H/.config/z-agent/.code/skills/$n" ] \
      && [ "$(readlink -f "$H/$d/$n")" = "$SKILLS/$n" ] || good=0
  done
done
if [ -n "$snames" ] && [ $good -eq 1 ]; then ok "installs skills for all three tools"; else bad "skill install $out"; fi

if [ "$(hookof antigravity "$H/.gemini/config/hooks.json")" = "$hcmd antigravity 6 -" ] \
   && [ "$(hookof claude "$H/.claude/settings.json")" = "$hcmd claude 6 -" ] \
   && [ "$(hookof codex "$H/.codex/hooks.json")" = "$hcmd codex 6 5000" ] && grep -q '^INFO Codex: .*/hooks' <<<"$out"; then
  ok "installs SessionStart hooks for all three tools"; else bad "hook install $out"; fi
if [ "$(turnof antigravity "$H/.gemini/config/hooks.json")" = "$hcmd antigravity turn 6 -" ] \
   && [ "$(turnof claude "$H/.claude/settings.json")" = "$hcmd claude turn 6 -" ] \
   && [ "$(turnof codex "$H/.codex/hooks.json")" = "$hcmd codex turn 6 -" ] \
   && grep -qx 'FIX  Antigravity: ~/.gemini/config/hooks.json PreInvocation hook added' <<<"$out" \
   && grep -qx 'FIX  Claude: ~/.claude/settings.json UserPromptSubmit hook added' <<<"$out"; then
  ok "installs per-turn hooks for all three tools"; else bad "turn hook install $out"; fi

if grep -q 'z-agent:begin' "$H/.codex/AGENTS.md" && ! grep -q "$root" "$H/.codex/AGENTS.md"; then
  ok "writes z-agent managed block in Codex AGENTS.md"; else bad "codex block $(cat "$H/.codex/AGENTS.md")"; fi

good=1
for d in .gemini/config/rules .claude/rules .codex/rules; do
  for n in $off_mods; do [ ! -L "$H/$d/$n" ] && [ ! -e "$H/$d/$n" ] || good=0; done
done
for n in $off_mods; do ! grep -q "$n" "$H/.codex/AGENTS.md" || good=0; done
grep -q '~/.codex/rules/publishing_approval.md' "$H/.codex/AGENTS.md" || good=0
for t in Antigravity Claude Codex; do
  grep -qx "INFO $t modules: on publishing_approval · off strategy (first install)" <<<"$out" || good=0
done
if [ $good -eq 1 ]; then ok "first install enables default module only"; else bad "first install modules $out $(cat "$H/.codex/AGENTS.md")"; fi

before=$(cat "$H/.codex/AGENTS.md")
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
if [ $rc -eq 0 ] && ! grep -q '^FIX' <<<"$out" && [ "$before" = "$(cat "$H/.codex/AGENTS.md")" ]; then
  ok "idempotent"; else bad "idempotent rc=$rc $out"; fi
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
if [ $rc -eq 0 ]; then ok "--check passes"; else bad "--check rc=$rc $out"; fi

# Byte-exact coexistence with unrelated sibling hooks
H=$S/coexist; tools3 "$H"; mkdir -p "$H/.gemini/config"
cat >"$H/.gemini/config/hooks.json" <<'EOF'
{
  "wt-manager": {
    "enabled": true,
    "SessionStart": [
      {
        "type": "command",
        "command": "$HOME/.local/bin/wt-manager-record hook"
      }
    ]
  }
}
EOF
cat >"$H/.codex/hooks.json" <<'EOF'
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "command": "bash '/home/u/.codex/wt-manager-state.sh' session",
            "timeout": 10,
            "type": "command"
          }
        ]
      }
    ]
  }
}
EOF
cp "$H/.gemini/config/hooks.json" "$S/jh.0"; cp "$H/.codex/hooks.json" "$S/ch.0"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
cp "$H/.gemini/config/hooks.json" "$S/jh.1"; cp "$H/.codex/hooks.json" "$S/ch.1"
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
if [ $rc -eq 0 ] && inserted_only "$S/jh.0" "$S/jh.1" && inserted_only "$S/ch.0" "$S/ch.1" \
   && [ "$(hookof antigravity "$S/jh.1")" = "$hcmd antigravity 6 -" ] && [ "$(hookof codex "$S/ch.1")" = "$hcmd codex 6 5000" ] \
   && [ $rc2 -eq 0 ] && ! grep -q '^FIX' <<<"$out2" && cmp -s "$S/jh.1" "$H/.gemini/config/hooks.json" \
   && cmp -s "$S/ch.1" "$H/.codex/hooks.json" && [ $rc3 -eq 0 ]; then
  ok "inserts alongside unrelated hooks without altering other bytes"; else bad "coexist rc=$rc/$rc2/$rc3 $out $out2 $(cat "$S/jh.1" "$S/ch.1")"; fi
out=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 0 ] && cmp -s "$S/jh.0" "$H/.gemini/config/hooks.json" && cmp -s "$S/ch.0" "$H/.codex/hooks.json" \
   && [ ! -e "$H/.claude/settings.json" ] && grep -q '^FIX  removed Codex: ~/.codex/hooks.json SessionStart hook$' <<<"$out"; then
  ok "uninstall restores sibling hook bytes and deletes settings.json created by install"; else bad "coexist uninstall rc=$rc $out"; fi

H=$S/claudeset; mkdir -p "$H/.claude"
good=1
for orig in '{\n  "model": "opus",\n  "env": {\n    "A": "1"\n  }\n}\n' \
            '{"hooks": {"SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "other"}]}]}}\n' \
            '{"hooks": {"Stop": []}}\n'; do
  printf "$orig" >"$H/.claude/settings.json"; cp "$H/.claude/settings.json" "$S/cs.0"
  HOME=$H "$BIN/ctx-install" >/dev/null 2>&1 || good=0
  inserted_only "$S/cs.0" "$H/.claude/settings.json" && [ "$(hookof claude "$H/.claude/settings.json")" = "$hcmd claude 6 -" ] || good=0
  HOME=$H "$BIN/ctx-install" --uninstall >/dev/null 2>&1 || good=0
  cmp -s "$S/cs.0" "$H/.claude/settings.json" || { good=0; cat "$H/.claude/settings.json"; }
done
if [ $good -eq 1 ]; then ok "merges into existing settings.json and restores original bytes on uninstall"; else bad "settings.json merge"; fi

# Malformed JSON or symlinked hook config is left untouched
H=$S/hookbad; mkdir -p "$H/.codex" "$H/.claude" "$H/elsewhere"
printf '{ not json\n' >"$H/.codex/hooks.json"
printf '{}\n' >"$H/elsewhere/settings.json"; ln -s ../elsewhere/settings.json "$H/.claude/settings.json"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc2=$?
HOME=$H "$BIN/ctx-install" --uninstall >/dev/null 2>&1; rc3=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ $rc3 -eq 0 ] && [ "$(cat "$H/.codex/hooks.json")" = "{ not json" ] \
   && [ "$(cat "$H/elsewhere/settings.json")" = "{}" ] && [ -L "$H/.claude/settings.json" ] \
   && grep -q '^WARN skipping Codex: ~/.codex/hooks.json SessionStart hook' <<<"$out" \
   && grep -q '^WARN skipping Claude: ~/.claude/settings.json SessionStart hook' <<<"$out"; then
  ok "leaves invalid JSON and symlinked hook configs untouched"; else bad "hook config protect rc=$rc/$rc2/$rc3 $out"; fi

# Drifted hook entry is flagged and updated; disabled Antigravity group stays disabled
H=$S/hookold; mkdir -p "$H/.codex" "$H/.gemini/antigravity"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
jset "$H/.codex/hooks.json" 'd["hooks"]["SessionStart"][0]["hooks"][0]["timeout"] = 15'
jset "$H/.gemini/config/hooks.json" 'd["z-agent"]["enabled"] = False'
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
if [ $rc -eq 1 ] && grep -qx 'WARN Codex: ~/.codex/hooks.json SessionStart hook needs update' <<<"$out" \
   && grep -qx 'OK   Antigravity: ~/.gemini/config/hooks.json SessionStart hook' <<<"$out" \
   && [ $rc2 -eq 0 ] && grep -qx 'FIX  Codex: ~/.codex/hooks.json SessionStart hook updated' <<<"$out2" \
   && [ "$(hookof codex "$H/.codex/hooks.json")" = "$hcmd codex 6 5000" ] && [ $rc3 -eq 0 ] \
   && python3 -c 'import json, sys; sys.exit(json.load(open(sys.argv[1]))["z-agent"]["enabled"] is not False)' "$H/.gemini/config/hooks.json"; then
  ok "updates drifted hook entry while preserving disabled Antigravity group"; else bad "hook update rc=$rc/$rc2/$rc3 $out $out2"; fi

# An install from before the per-turn hook gains it, and uninstall still deletes files it created.
H=$S/hookup; tools3 "$H"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
jset "$H/.gemini/config/hooks.json" 'del d["z-agent-turn"]'
jset "$H/.claude/settings.json" 'del d["hooks"]["UserPromptSubmit"]'
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
t2=$(turnof claude "$H/.claude/settings.json")
out3=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc3=$?
if [ $rc -eq 1 ] && grep -qx 'WARN Antigravity: ~/.gemini/config/hooks.json PreInvocation hook not installed' <<<"$out" \
   && grep -qx 'OK   Claude: ~/.claude/settings.json SessionStart hook' <<<"$out" \
   && [ $rc2 -eq 0 ] && grep -qx 'FIX  Claude: ~/.claude/settings.json UserPromptSubmit hook added' <<<"$out2" \
   && [ "$t2" = "$hcmd claude turn 6 -" ] \
   && [ $rc3 -eq 0 ] && [ ! -e "$H/.claude/settings.json" ] && [ ! -e "$H/.gemini/config/hooks.json" ] \
   && grep -qx 'FIX  removed Claude: ~/.claude/settings.json UserPromptSubmit hook (deleted file containing only our hooks)' <<<"$out3"; then
  ok "adds the per-turn hook to an older install and uninstall removes both"; else bad "turn upgrade rc=$rc/$rc2/$rc3 $out $out2 $out3"; fi

lim=$(sed -n 's/^LIMIT = \([0-9.]*\)$/\1/p' "$BIN/ctx-hook"); gr=$(sed -n 's/^GRACE = \([0-9.]*\)$/\1/p' "$BIN/ctx-hook")
to=$(sed -n 's/^HOOK_TIMEOUT = \([0-9]*\)$/\1/p' "$BIN/ctx-install")
if [ -n "$lim" ] && [ -n "$gr" ] && [ -n "$to" ] \
   && python3 -c 'import sys; l, g, t = map(float, sys.argv[1:]); sys.exit(not l + 2 * g < t)' "$lim" "$gr" "$to"; then
  ok "ctx-hook timeout plus grace stays below hook timeout ($lim + 2 x $gr < $to)"; else bad "hook timeout [$lim] [$gr] [$to]"; fi

# Optional modules --with and --without
H=$S/mods; tools3 "$H"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
out=$(HOME=$H "$BIN/ctx-install" --with strategy 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
good=1
for d in .gemini/config/rules .claude/rules .codex/rules; do
  for n in $off_mods; do
    [ "$(readlink "$H/$d/$n")" = "$H/.config/z-agent/.code/rules/$n" ] && [ "$(readlink -f "$H/$d/$n")" = "$RULES/$n" ] || good=0
  done
done
for n in $off_mods; do grep -q "~/.codex/rules/$n" "$H/.codex/AGENTS.md" || good=0; done
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ $rc3 -eq 0 ] && [ $good -eq 1 ] && ! grep -q '^FIX' <<<"$out2" \
   && grep -qx 'INFO Claude modules: on publishing_approval, strategy · off none' <<<"$out2"; then
  ok "--with modules persist across subsequent runs"; else bad "--with rc=$rc/$rc2/$rc3 $out $out2 $out3"; fi

out=$(HOME=$H "$BIN/ctx-install" --without publishing_approval,strategy 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
good=1
for d in .gemini/config/rules .claude/rules .codex/rules; do
  [ ! -L "$H/$d/publishing_approval.md" ] && [ ! -L "$H/$d/agent_strategy.md" ] \
    && [ -L "$H/$d/$first" ] || good=0
done
! grep -q 'publishing_approval\|agent_strategy' "$H/.codex/AGENTS.md" || good=0
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ $rc3 -eq 0 ] && [ $good -eq 1 ] && ! grep -q '^FIX' <<<"$out2" \
   && grep -qx 'FIX  Antigravity: removed ~/.gemini/config/rules/publishing_approval.md (disabled module)' <<<"$out"; then
  ok "--without modules stay off on subsequent runs"; else bad "--without rc=$rc/$rc2/$rc3 $out $out2 $out3"; fi

H=$S/modcheck; tools3 "$H"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
out=$(HOME=$H "$BIN/ctx-install" --check --with strategy 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --check --without publishing_approval 2>&1); rc2=$?
if [ $rc -eq 1 ] && [ $rc2 -eq 1 ] && [ ! -e "$H/.claude/rules/agent_strategy.md" ] && [ -L "$H/.claude/rules/publishing_approval.md" ] \
   && grep -qx 'WARN Claude: ~/.claude/rules/agent_strategy.md not installed' <<<"$out" \
   && grep -qx 'WARN Claude: ~/.claude/rules/publishing_approval.md should be removed (disabled module)' <<<"$out2"; then
  ok "--check reports module changes without modifying links"; else bad "--check modules rc=$rc/$rc2 $out $out2"; fi

out=$(HOME=$H "$BIN/ctx-install" --tools claude --with strategy 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -L "$H/.claude/rules/agent_strategy.md" ] && [ ! -e "$H/.gemini/config/rules/agent_strategy.md" ] \
   && [ ! -e "$H/.codex/rules/agent_strategy.md" ] && ! grep -q agent_strategy "$H/.codex/AGENTS.md"; then
  ok "--tools scopes --with to selected tool"; else bad "--tools --with rc=$rc $out"; fi

# No detected tools installs only .code, and --check exits 1
H=$S/none; mkdir -p "$H"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 1 ] && [ "$(readlink "$H/.config/z-agent/.code")" = "$root" ] \
   && [ -z "$(ls -A "$H" | grep -vx .config)" ] && grep -q '^WARN no tools detected' <<<"$out" \
   && grep -q '^WARN no tools detected' <<<"$out2"; then
  ok "installs only .code when no tools are detected and fails --check"; else bad "no tools rc=$rc/$rc2 $out $out2"; fi

H=$S/codexonly; mkdir -p "$H/.codex"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -L "$H/.codex/rules/$first" ] && grep -q 'z-agent:begin' "$H/.codex/AGENTS.md" \
   && [ -L "$H/.agents/skills/$sfirst" ] && [ ! -e "$H/.claude" ] && [ ! -e "$H/.gemini" ] \
   && grep -q '^INFO tools: Codex ' <<<"$out"; then
  ok "installs only for detected tools"; else bad "detected tool rc=$rc $out"; fi

H=$S/chosen; mkdir -p "$H/.codex"
out=$(HOME=$H "$BIN/ctx-install" --tools claude 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --check --tools claude 2>&1); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && [ -L "$H/.claude/rules/$first" ] && [ -L "$H/.claude/skills/$sfirst" ] \
   && [ "$(hookof claude "$H/.claude/settings.json")" = "$hcmd claude 6 -" ] && [ ! -e "$H/.codex/hooks.json" ] \
   && [ ! -e "$H/.codex/rules" ] && [ ! -e "$H/.codex/AGENTS.md" ] && [ ! -e "$H/.agents" ] && [ ! -e "$H/.gemini" ]; then
  ok "--tools overrides auto-detection"; else bad "--tools rc=$rc/$rc2 $out $out2"; fi

H=$S/badarg; mkdir -p "$H"
good=1
for args in "--tools bogus" "--tools" "--tools antigravity,bogus" "--check --uninstall" "--frob" \
            "--with bogus" "--with" "--with strategy --without strategy" \
            "--uninstall --with strategy" "--without publishing_approval --uninstall"; do
  HOME=$H "$BIN/ctx-install" $args >/dev/null 2>&1
  [ $? -eq 2 ] || good=0
done
if [ $good -eq 1 ] && [ -z "$(ls -A "$H")" ]; then ok "invalid arguments exit 2"; else bad "invalid args [$(ls -A "$H")]"; fi

H=$S/empty; mkdir -p "$H/.codex"
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
if [ $rc -ne 0 ] && [ ! -e "$H/.claude" ] && [ ! -e "$H/.config" ] && [ ! -e "$H/.codex/rules" ] && [ ! -e "$H/.codex/hooks.json" ] \
   && grep -qx 'WARN Codex: ~/.codex/hooks.json SessionStart hook not installed' <<<"$out"; then
  ok "--check fails without writing on fresh HOME"; else bad "--check fresh rc=$rc $out"; fi
if grep -q '^WARN Codex: ~/.agents/skills missing' <<<"$out" && [ ! -e "$H/.agents" ] && [ ! -e "$H/.gemini" ]; then
  ok "--check reports missing skills directory"; else bad "--check skills $out"; fi

H=$S/existing; mkdir -p "$H/.codex" "$H/.claude/rules"
printf '# mine\n' > "$H/.codex/AGENTS.md"
ln -s "$RULES/deleted_rule.md" "$H/.claude/rules/deleted_rule.md"
printf 'x\n' > "$H/.claude/rules/other.md"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
if [ $rc -eq 0 ] && [ "$(head -1 "$H/.codex/AGENTS.md")" = "# mine" ] \
   && [ "$(grep -c 'z-agent:begin' "$H/.codex/AGENTS.md")" = 1 ] \
   && [ ! -L "$H/.claude/rules/deleted_rule.md" ] && [ -f "$H/.claude/rules/other.md" ]; then
  ok "preserves user files and removes deleted rule symlinks"; else bad "existing files rc=$rc $out"; fi

H=$S/linked; mkdir -p "$H/.codex" "$H/elsewhere/rules" "$H/.claude" "$H/.agents/rules" "$H/dev/z-agent-ext/rules" "$H/.config/z-agent-ext"
printf '# cfg\n' > "$H/elsewhere/AGENTS.md"
printf 'dot\n' > "$H/.agents/rules/cfg.md"
printf 'ext\n' > "$H/dev/z-agent-ext/rules/agent_context_ext.md"
ln -s "$H/dev/z-agent-ext" "$H/.config/z-agent-ext/.code"
ln -s ../elsewhere/AGENTS.md "$H/.codex/AGENTS.md"
ln -s ../elsewhere/rules "$H/.claude/rules"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
if [ $rc -eq 3 ] && [ "$(cat "$H/elsewhere/AGENTS.md")" = "# cfg" ] \
   && [ -z "$(ls "$H/elsewhere/rules")" ] && grep -q 'symlink' <<<"$out"; then
  ok "protects symlinked AGENTS.md and rules directories"; else bad "symlink protect rc=$rc $out"; fi
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
if [ $rc -eq 3 ] && grep -qx 'INFO Codex modules: not loaded (enabled publishing_approval · off strategy)' <<<"$out" \
   && grep -q '^WARN Codex: rules NOT loaded\. ~/\.codex/AGENTS\.md is a symlink to \.\./elsewhere/AGENTS\.md' <<<"$out" \
   && grep -qx 'INFO Claude modules: not loaded (enabled publishing_approval · off strategy) (first install)' <<<"$out" \
   && grep -q '^WARN Claude: rules NOT loaded\. ~/\.claude/rules is a symlink to \.\./elsewhere/rules' <<<"$out" \
   && [ "$(cat "$H/elsewhere/AGENTS.md")" = "# cfg" ]; then
  ok "symlinked Codex AGENTS.md and empty symlinked rules dir both report rules NOT loaded and exit 3"; else bad "symlink not loaded rc=$rc $out"; fi
sed -n '/^<!-- z-agent:begin/,/^<!-- z-agent:end -->$/p' <<<"$out" >>"$H/elsewhere/AGENTS.md"
cp "$H/elsewhere/AGENTS.md" "$S/cfg.1"
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1; rc2=$?
if [ $rc -eq 3 ] && [ $rc2 -eq 3 ] && grep -qx 'INFO Codex modules: on publishing_approval · off strategy' <<<"$out" \
   && grep -qx 'OK   Codex: ~/.codex/AGENTS.md block' <<<"$out" \
   && grep -qx 'INFO Claude modules: not loaded (enabled publishing_approval · off strategy) (first install)' <<<"$out" \
   && grep -q '^WARN Claude: rules NOT loaded\. ~/\.claude/rules is a symlink to \.\./elsewhere/rules' <<<"$out" \
   && [ -z "$(ls "$H/elsewhere/rules")" ] && cmp -s "$S/cfg.1" "$H/elsewhere/AGENTS.md"; then
  ok "block loads Codex rules while empty symlinked Claude rules dir still reports NOT loaded and exits 3"; else bad "claude empty symlink rc=$rc/$rc2 $out"; fi
for n in $names; do ln -s "$H/.config/z-agent/.code/rules/$n" "$H/elsewhere/rules/$n"; done
ln -s ../../.agents/rules/cfg.md "$H/elsewhere/rules/cfg.md"
ln -s "$H/.config/z-agent-ext/.code/rules/agent_context_ext.md" "$H/elsewhere/rules/agent_context_ext.md"
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] && grep -qx 'INFO Claude modules: on publishing_approval · off strategy' <<<"$out" \
   && grep -qx "OK   Claude: ~/.claude/rules/$first" <<<"$out" \
   && grep -qx 'OK   Claude: ~/.claude/rules/publishing_approval.md' <<<"$out" \
   && ! grep -q '^WARN' <<<"$out" && ! grep -q '^WARN' <<<"$out2"; then
  ok "symlinked rules dir with all expected .code links reports OK and ignores dotfiles and companion extensions"; else bad "symlink rules ok rc=$rc/$rc2 $out ---- $out2"; fi
out=$(HOME=$H "$BIN/ctx-install" --tools codex --with strategy 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -qx 'INFO Codex modules: on publishing_approval, strategy · off none' <<<"$out" \
   && grep -q '^WARN Codex: ~/\.codex/AGENTS\.md is a symlink to \.\./elsewhere/AGENTS\.md whose z-agent block is out of date' <<<"$out" \
   && ! grep -q 'NOT loaded' <<<"$out" && cmp -s "$S/cfg.1" "$H/elsewhere/AGENTS.md"; then
  ok "an older block in the link target is reported out of date, not NOT loaded"; else bad "codex stale block rc=$rc $out"; fi
out=$(HOME=$H "$BIN/ctx-install" --tools claude --with strategy 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --check --tools claude --with strategy 2>&1); rc2=$?
out3=$(HOME=$H "$BIN/ctx-install" --tools claude --without publishing_approval 2>&1); rc3=$?
rm -f "$H/elsewhere/rules/$first"
out4=$(HOME=$H "$BIN/ctx-install" --check --tools claude 2>&1); rc4=$?
if [ $rc -eq 3 ] && [ $rc2 -eq 3 ] && [ ! -e "$H/elsewhere/rules/agent_strategy.md" ] \
   && grep -qx 'INFO Claude modules: on publishing_approval · not loaded strategy · off none' <<<"$out" \
   && grep -q '^WARN Claude: rules incomplete\.' <<<"$out" \
   && grep -q 'agent_strategy\.md' <<<"$out" \
   && [ $rc3 -eq 3 ] && [ -L "$H/elsewhere/rules/publishing_approval.md" ] \
   && grep -qx 'INFO Claude modules: on none · still linked publishing_approval · off strategy' <<<"$out3" \
   && grep -q 'Disabled module still linked: publishing_approval\.md' <<<"$out3" \
   && [ $rc4 -eq 3 ] && grep -q 'core rule not loaded' <<<"$out4" && grep -q '^WARN Claude: rules incomplete\.' <<<"$out4"; then
  ok "partial symlinked rules dir reports unloaded optional, still-linked disabled, and missing core rules with exit 3"; else bad "partial symlink rules rc=$rc/$rc2/$rc3/$rc4 [$out] [$out3] [$out4]"; fi
ln -sfn ../missing-rules "$H/.claude/rules"
out=$(HOME=$H "$BIN/ctx-install" --check --tools claude 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --tools claude 2>&1); rc2=$?
rm -f "$H/.codex/hooks.json"
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
out4=$(HOME=$H "$BIN/ctx-install" 2>&1); rc4=$?
out5=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc5=$?
if [ $rc -eq 3 ] && [ $rc2 -eq 3 ] && [ -L "$H/.claude/rules" ] && [ "$(readlink "$H/.claude/rules")" = "../missing-rules" ] \
   && grep -qx 'INFO Claude modules: not loaded (enabled publishing_approval · off strategy) (first install)' <<<"$out" \
   && grep -q '^WARN Claude: rules NOT loaded\. ~/\.claude/rules is a broken symlink to \.\./missing-rules' <<<"$out" \
   && [ $rc3 -eq 1 ] && [ $rc4 -eq 3 ] && [ $rc5 -eq 3 ]; then
  ok "broken symlinked rules dir exits 3 while --check exit 1 takes precedence for install-fixable TODO"; else bad "broken symlink rules rc=$rc/$rc2/$rc3/$rc4/$rc5 [$out] [$out3]"; fi

# Direct rule link migrates through .code
H=$S/legacy; mkdir -p "$H/dev" "$H/.gemini/config/rules"
ln -s "$root" "$H/dev/z-agent"
ln -s "../../../dev/z-agent/rules/$first" "$H/.gemini/config/rules/$first"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q "^FIX  Antigravity: ~/.gemini/config/rules/$first" <<<"$out" \
   && [ "$(readlink "$H/.gemini/config/rules/$first")" = "$H/.config/z-agent/.code/rules/$first" ]; then
  ok "migrates direct clone rule link through .code"; else bad "direct link rc=$rc $out"; fi

H=$S/other; mkdir -p "$H/.config/z-agent" "$S/other-clone/rules"
ln -s "$S/other-clone" "$H/.config/z-agent/.code"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -ne 0 ] && [ "$(readlink "$H/.config/z-agent/.code")" = "$S/other-clone" ] \
   && [ ! -e "$H/.claude" ] && grep -q 'other-clone' <<<"$out"; then
  ok "leaves .code pointing to another clone untouched"; else bad "other clone rc=$rc/$rc2 $out"; fi

H=$S/moved; mkdir -p "$H/.config/z-agent"
ln -s "$S/gone" "$H/.config/z-agent/.code"
out0=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc0=$?
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
if [ $rc0 -ne 0 ] && grep -q "^WARN code: .* points to a missing path ($S/gone)" <<<"$out0" \
   && [ $rc -eq 0 ] && [ "$(readlink "$H/.config/z-agent/.code")" = "$root" ]; then
  ok "broken .code fails --check and install repairs it"; else bad "broken .code rc=$rc0/$rc $out0 $out"; fi

C2=$S/code-strat; mkdir -p "$C2" "$S/strat2"
cp -R "$root/bin" "$root/rules" "$root/skills" "$C2/"
printf '# s\n' > "$S/strat2/STRATEGY.md"; ln -s "$S/strat2" "$C2/.strategy"
H=$S/stratwarn; tools3 "$H"
out=$(HOME=$H "$C2/bin/ctx-install" 2>&1); rc=$?
out2=$(HOME=$H "$C2/bin/ctx-install" --check 2>&1); rc2=$?
out3=$(HOME=$H "$C2/bin/ctx-install" --with strategy 2>&1); rc3=$?
if [ $rc -eq 0 ] && [ "$(grep -c '^WARN .*strategy module is off' <<<"$out")" -eq 3 ] \
   && [ $rc2 -eq 0 ] && grep -q '^WARN .*strategy module is off' <<<"$out2" \
   && [ $rc3 -eq 0 ] && ! grep -q 'strategy module is off' <<<"$out3"; then
  ok "warns when strategy layer exists but strategy module is off"; else bad "strategy module warn rc=$rc/$rc2/$rc3 $out $out2"; fi

H=$S/skillown; mkdir -p "$H/.agents/skills/z-ctx-on" "$H/.codex" "$H/.claude" "$H/elsewhere/skills" "$H/.gemini/config/skills"
printf 'mine\n' > "$H/.agents/skills/z-ctx-on/SKILL.md"
ln -s ../elsewhere/skills "$H/.claude/skills"
ln -s "$H/elsewhere/other" "$H/.gemini/config/skills/z-ctx-off"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
out_c=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc_c=$?
if [ $rc -eq 3 ] && [ $rc_c -eq 1 ] && [ ! -L "$H/.agents/skills/z-ctx-on" ] && [ "$(cat "$H/.agents/skills/z-ctx-on/SKILL.md")" = mine ] \
   && [ -z "$(ls "$H/elsewhere/skills")" ] && [ "$(readlink "$H/.gemini/config/skills/z-ctx-off")" = "$H/elsewhere/other" ] \
   && [ "$(readlink "$H/.agents/skills/z-ctx-off")" = "$H/.config/z-agent/.code/skills/z-ctx-off" ] \
   && grep -q '^WARN Codex: ~/.agents/skills/z-ctx-on' <<<"$out" \
   && grep -q '^WARN Claude: skills NOT loaded\. ~/\.claude/skills is a symlink to \.\./elsewhere/skills' <<<"$out"; then
  ok "protects user skill directories and reports empty symlinked skills dir with exit 3"; else bad "skill protect rc=$rc/$rc_c $out"; fi
ln -s "$H/.config/z-agent/.code/skills/$sfirst" "$H/elsewhere/skills/$sfirst"
out_p=$(HOME=$H "$BIN/ctx-install" --check --tools claude 2>&1); rc_p=$?
for n in $snames; do ln -sfn "$H/.config/z-agent/.code/skills/$n" "$H/elsewhere/skills/$n"; done
out_ok=$(HOME=$H "$BIN/ctx-install" --check --tools claude 2>&1); rc_ok=$?
ln -sfn ../missing-skills "$H/.claude/skills"
out_bk=$(HOME=$H "$BIN/ctx-install" --check --tools claude 2>&1); rc_bk=$?
if [ $rc_p -eq 3 ] && grep -qx "OK   Claude: ~/.claude/skills/$sfirst" <<<"$out_p" && grep -q '^WARN Claude: skills incomplete\.' <<<"$out_p" \
   && [ $rc_ok -eq 0 ] && ! grep -q '^WARN' <<<"$out_ok" && grep -qx "OK   Claude: ~/.claude/skills/$sfirst" <<<"$out_ok" \
   && [ $rc_bk -eq 3 ] && grep -q '^WARN Claude: skills NOT loaded\. ~/\.claude/skills is a broken symlink to \.\./missing-skills' <<<"$out_bk"; then
  ok "symlinked skills dir handles partial, complete, and broken states cleanly"; else bad "symlink skills rc=$rc_p/$rc_ok/$rc_bk [$out_p] [$out_ok] [$out_bk]"; fi

H=$S/skillgone; tools3 "$H"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
ln -s "$H/.config/z-agent/.code/skills/z-old" "$H/.claude/skills/z-old"
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
if [ $rc -ne 0 ] && [ $rc2 -eq 0 ] && grep -q 'z-old' <<<"$out" && [ ! -L "$H/.claude/skills/z-old" ]; then
  ok "cleans up deleted skill symlinks"; else bad "deleted skill rc=$rc/$rc2 $out $out2"; fi

# Shadowed or other-clone links fail --check while staying untouched
H=$S/oldlink; tools3 "$H"
mkdir -p "$S/oldclone/rules" "$H/elsewhere/other"
printf 'old\n' >"$S/oldclone/rules/$first"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
ln -sfn "$S/oldclone/rules/$first" "$H/.claude/rules/$first"
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" 2>&1); rc2=$?
rm -f "$S/oldclone/rules/$first"
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
if [ $rc -eq 1 ] && [ $rc2 -eq 0 ] && [ $rc3 -eq 1 ] \
   && [ "$(readlink "$H/.claude/rules/$first")" = "$S/oldclone/rules/$first" ] \
   && grep -q "^WARN Claude: ~/.claude/rules/$first points elsewhere" <<<"$out" \
   && grep -q "^WARN Claude: ~/.claude/rules/$first points elsewhere" <<<"$out3"; then
  ok "--check fails on live or broken other-clone rule link while install leaves it untouched"
else
  bad "other-clone rule link rc=$rc/$rc2/$rc3 $out $out2 $out3"
fi

rm -f "$H/.claude/rules/$first"
printf 'copied\n' >"$H/.claude/rules/$first"
out=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc=$?
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1; rc2=$?
rm -f "$H/.claude/rules/$first"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
ln -sfn "$H/elsewhere/other" "$H/.gemini/config/skills/$sfirst"
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
if [ $rc -eq 1 ] && [ $rc2 -eq 0 ] && [ $rc3 -eq 1 ] \
   && grep -q "^WARN Claude: ~/.claude/rules/$first already exists as a regular file or directory" <<<"$out" \
   && grep -q "^WARN Antigravity: ~/.gemini/config/skills/$sfirst points elsewhere" <<<"$out3" \
   && [ "$(readlink "$H/.gemini/config/skills/$sfirst")" = "$H/elsewhere/other" ]; then
  ok "--check fails on shadowed regular rule file and other-target skill link"
else
  bad "shadowed rule/skill rc=$rc/$rc2/$rc3 $out $out3"
fi

# Pre-rename agent-context Codex markers are treated as unrelated user text
H=$S/preblock; mkdir -p "$H/.codex"
printf '<!-- agent-context:begin -->\nold note\n<!-- agent-context:end -->\n' >"$H/.codex/AGENTS.md"
cp "$H/.codex/AGENTS.md" "$S/preblock.0"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc=$?
after_install=$(cat "$H/.codex/AGENTS.md")
out2=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc2=$?
if [ $rc -eq 0 ] && [ $rc2 -eq 0 ] \
   && grep -q 'agent-context:begin' <<<"$after_install" && grep -q 'z-agent:begin' <<<"$after_install" \
   && cmp -s "$S/preblock.0" "$H/.codex/AGENTS.md"; then
  ok "treats pre-rename agent-context Codex markers as unrelated user text"
else
  bad "pre-rename codex marker rc=$rc/$rc2 [$after_install] $out $out2"
fi

# Stale links into other z-agent clones fail --check; dotfiles, companion extensions, and pre-rename paths pass
H=$S/stale; tools3 "$H"
mkdir -p "$H/.agents/rules" "$H/dev/z-agent-ext/rules" "$H/.config/z-agent-ext" "$S/other-copy/rules"
printf 'dot\n' >"$H/.agents/rules/cfg.md"
printf 'ext\n' >"$H/dev/z-agent-ext/rules/agent_context_ext.md"
ln -s "$H/dev/z-agent-ext" "$H/.config/z-agent-ext/.code"
printf 'core\n' >"$S/other-copy/rules/$first"
printf 'strat\n' >"$S/other-copy/rules/agent_strategy.md"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
ln -s ../../.agents/rules/cfg.md "$H/.claude/rules/cfg.md"
ln -s "$H/dev/z-agent-ext/rules/agent_context_ext.md" "$H/.claude/rules/agent_context_ext.md"
ln -s "$H/.config/z-agent-ext/.code/rules/agent_context_ext.md" "$H/.codex/rules/agent_context_ext.md"
ln -s "$H/.config/agent-context/.code/rules/agent_context_legacy.md" "$H/.claude/rules/agent_context_legacy.md"
ln -s "$H/dev/z-agent-context/skills/z-ctx-old" "$H/.claude/skills/z-ctx-old"
out0=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc0=$?
rm -f "$H/.claude/rules/agent_context_legacy.md" "$H/.claude/skills/z-ctx-old"

ln -s "$S/other-copy/rules/agent_strategy.md" "$H/.claude/rules/agent_strategy.md"
out1=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc1=$?
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1; rc1i=$?
kept1=$( [ -L "$H/.claude/rules/agent_strategy.md" ] && echo 1 || echo 0 )
rm -f "$H/.claude/rules/agent_strategy.md"

ln -s "$H/dev/z-agent/skills/z-ctx-old" "$H/.claude/skills/z-ctx-old"
out2=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc2=$?
rm -f "$H/.claude/skills/z-ctx-old"

ln -s "$H/worktrees/z-agent/w-old/rules/old_rule.md" "$H/.claude/rules/old_rule.md"
out3=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc3=$?
rm -f "$H/.claude/rules/old_rule.md"

ln -s "$H/gone/agent_strategy.md" "$H/.claude/rules/agent_strategy.md"
out4=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc4=$?
rm -f "$H/.claude/rules/agent_strategy.md"

out5=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc5=$?
if [ $rc0 -eq 0 ] && [ $rc1 -eq 1 ] && [ $rc1i -eq 0 ] && [ "$kept1" = 1 ] \
   && [ $rc2 -eq 1 ] && [ $rc3 -eq 1 ] && [ $rc4 -eq 1 ] && [ $rc5 -eq 0 ] \
   && grep -q 'agent_strategy.md points to another clone' <<<"$out1" \
   && grep -q 'z-ctx-old points to another clone' <<<"$out2" \
   && grep -q 'old_rule.md points to another clone' <<<"$out3" \
   && grep -q 'agent_strategy.md points to a missing path' <<<"$out4"; then
  ok "--check flags other-clone links without false positives on dotfiles, companion extensions, or pre-rename names"
else
  bad "stale links rc=$rc0/$rc1/$rc1i/$kept1/$rc2/$rc3/$rc4/$rc5 [$out0] [$out1] [$out2] [$out3] [$out4]"
fi

# Exit code 1 takes precedence over exit code 3 (Codex rules not loaded)
H=$S/prec; mkdir -p "$H/.claude" "$H/.codex" "$H/elsewhere" "$S/oldprec/rules"
printf '# cfg\n' >"$H/elsewhere/AGENTS.md"
ln -s ../elsewhere/AGENTS.md "$H/.codex/AGENTS.md"
printf 'old\n' >"$S/oldprec/rules/$first"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
HOME=$H "$BIN/ctx-install" --check >/dev/null 2>&1; rc_base=$?
ln -sfn "$S/oldprec/rules/$first" "$H/.claude/rules/$first"
HOME=$H "$BIN/ctx-install" --check >/dev/null 2>&1; rc_both=$?
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1; rc_inst=$?
rm -f "$H/.claude/rules/$first"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
HOME=$H "$BIN/ctx-install" --check >/dev/null 2>&1; rc_after=$?
if [ $rc_base -eq 3 ] && [ $rc_both -eq 1 ] && [ $rc_inst -eq 3 ] && [ $rc_after -eq 3 ]; then
  ok "--check exit 1 takes precedence over exit 3 when old-clone link and unloaded Codex coexist"
else
  bad "precedence rc=$rc_base/$rc_both/$rc_inst/$rc_after"
fi

# Uninstall removes only our links, Codex block, hook entries, and .code
C=$S/code; mkdir -p "$C" "$S/data" "$S/strat"
cp -R "$root/bin" "$root/rules" "$root/skills" "$C/"
echo keep > "$S/data/keep"
ln -s "$S/data" "$C/.context"; ln -s "$S/strat" "$C/.strategy"
H=$S/un; tools3 "$H"
mkdir -p "$H/.claude/rules" "$H/.agents/skills/mine" "$H/.gemini/config/skills" "$H/elsewhere/ext"
printf '# mine\n' > "$H/.codex/AGENTS.md"
printf 'x\n' > "$H/.claude/rules/other.md"
printf 'mine\n' > "$H/.agents/skills/mine/SKILL.md"
ln -s "$H/elsewhere/ext" "$H/.gemini/config/skills/ext"
printf '{"wt-manager": {}}\n' > "$H/.gemini/config/hooks.json"
HOME=$H "$C/bin/ctx-install" --with strategy >/dev/null 2>&1
installed=$(leftover "$H" "$C")
out=$(HOME=$H "$C/bin/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 0 ] && grep -q agent_strategy.md <<<"$installed" && [ -z "$(leftover "$H" "$C")" ] \
   && [ ! -L "$H/.config/z-agent/.code" ] && printf '# mine\n' | cmp -s - "$H/.codex/AGENTS.md" \
   && [ -f "$H/.claude/rules/other.md" ] && [ -f "$H/.agents/skills/mine/SKILL.md" ] \
   && [ "$(readlink "$H/.gemini/config/skills/ext")" = "$H/elsewhere/ext" ] \
   && [ "$(cat "$H/.gemini/config/hooks.json")" = '{"wt-manager": {}}' ] \
   && [ "$(readlink "$C/.context")" = "$S/data" ] && [ -f "$S/data/keep" ] && [ "$(readlink "$C/.strategy")" = "$S/strat" ]; then
  ok "--uninstall removes only our items and keeps user files and data"; else bad "--uninstall rc=$rc [$installed] $out"; fi

out=$(HOME=$H "$C/bin/ctx-install" --uninstall 2>&1); rc=$?
out2=$(HOME=$H "$C/bin/ctx-install" --check 2>&1); rc2=$?
if [ $rc -eq 0 ] && ! grep -q '^FIX' <<<"$out" && [ $rc2 -ne 0 ]; then
  ok "--uninstall is idempotent"; else bad "--uninstall idempotent rc=$rc/$rc2 $out"; fi

H=$S/unpart; tools3 "$H"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
out=$(HOME=$H "$BIN/ctx-install" --uninstall --tools codex 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -L "$H/.codex/rules/$first" ] && [ ! -e "$H/.codex/AGENTS.md" ] && [ ! -L "$H/.agents/skills/$sfirst" ] \
   && [ ! -e "$H/.codex/hooks.json" ] && [ "$(hookof claude "$H/.claude/settings.json")" = "$hcmd claude 6 -" ] \
   && [ -L "$H/.claude/rules/$first" ] && [ -L "$H/.gemini/config/skills/$sfirst" ] \
   && [ "$(readlink "$H/.config/z-agent/.code")" = "$root" ]; then
  ok "--uninstall --tools removes only selected tool and keeps .code"; else bad "--uninstall --tools rc=$rc $out"; fi

H=$S/unother; tools3 "$H"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
cat "$H/.gemini/config/hooks.json" "$H/.claude/settings.json" "$H/.codex/hooks.json" >"$S/hooks.before"
out=$(HOME=$H "$C/bin/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -ne 0 ] && [ "$(readlink "$H/.config/z-agent/.code")" = "$root" ] && [ -L "$H/.claude/rules/$first" ] \
   && cat "$H/.gemini/config/hooks.json" "$H/.claude/settings.json" "$H/.codex/hooks.json" | cmp -s - "$S/hooks.before" \
   && grep -qF "$root" <<<"$out"; then
  ok "--uninstall refuses to remove another clone's install"; else bad "--uninstall other clone rc=$rc $out"; fi

H=$S/unlinked; mkdir -p "$H/.codex" "$H/elsewhere"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
mv "$H/.codex/AGENTS.md" "$H/elsewhere/AGENTS.md" && ln -s ../elsewhere/AGENTS.md "$H/.codex/AGENTS.md"
before=$(cat "$H/elsewhere/AGENTS.md")
out=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 0 ] && [ -L "$H/.codex/AGENTS.md" ] && [ "$(cat "$H/elsewhere/AGENTS.md")" = "$before" ] \
   && grep -q '^WARN Codex: ~/.codex/AGENTS.md' <<<"$out"; then
  ok "--uninstall leaves symlinked AGENTS.md untouched"; else bad "--uninstall symlink rc=$rc $out"; fi

# Uninstall removes only our handler from mixed hook entries and preserves user commands/events
H=$S/unmixed; tools3 "$H"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
jset "$H/.claude/settings.json" 'd["hooks"]["SessionStart"][0]["matcher"] = "startup"; d["hooks"]["SessionStart"][0]["hooks"].append({"type": "command", "command": "echo mine"})'
jset "$H/.codex/hooks.json" 'd["hooks"]["SessionStart"][0]["hooks"].append({"type": "command", "command": "echo codex-mine"})'
jset "$H/.gemini/config/hooks.json" 'd["z-agent"]["Stop"] = [{"type": "command", "command": "echo user-added"}]'
out=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -L "$H/.config/z-agent/.code" ] && [ ! -e "$H/.config/z-agent/created-hooks" ] \
   && ! grep -q 'ctx-hook' "$H/.claude/settings.json" "$H/.codex/hooks.json" "$H/.gemini/config/hooks.json" \
   && python3 - "$H/.claude/settings.json" "$H/.codex/hooks.json" "$H/.gemini/config/hooks.json" <<'EOF'
import json, sys
cl, co, ag = [json.load(open(p)) for p in sys.argv[1:4]]
assert cl == {"hooks": {"SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "echo mine"}]}]}}
assert co == {"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "echo codex-mine"}]}]}}
assert ag == {"z-agent": {"Stop": [{"type": "command", "command": "echo user-added"}]}}
EOF
then ok "--uninstall removes only our handler from mixed hook entries"; else bad "mixed hook uninstall rc=$rc $out"; fi

H=$S/unmixedag; mkdir -p "$H/.gemini/antigravity"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
jset "$H/.gemini/config/hooks.json" 'd["z-agent"]["SessionStart"].append({"type": "command", "command": "echo ag-mine"})'
out=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -L "$H/.config/z-agent/.code" ] && ! grep -q 'ctx-hook' "$H/.gemini/config/hooks.json" \
   && python3 -c 'import json, sys; assert json.load(open(sys.argv[1])) == {"z-agent": {"SessionStart": [{"type": "command", "command": "echo ag-mine"}]}}' "$H/.gemini/config/hooks.json"; then
  ok "--uninstall removes only our handler from mixed Antigravity SessionStart"; else bad "mixed ag SessionStart rc=$rc $out"; fi

# Unremovable hook references warn, keep .code, and exit 1 until cleaned up
H=$S/unkept; tools3 "$H"; mkdir -p "$H/elsewhere"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
mv "$H/.claude/settings.json" "$H/elsewhere/settings.json"
ln -s ../elsewhere/settings.json "$H/.claude/settings.json"
printf '{ not json %s\n' "$hcmd" >"$H/.codex/hooks.json"
jset "$H/.gemini/config/hooks.json" 'd["other"] = d.pop("z-agent")'
out=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc=$?
out2=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc2=$?
if [ $rc -eq 1 ] && [ $rc2 -eq 1 ] && [ -L "$H/.config/z-agent/.code" ] \
   && grep -q '^WARN did not remove Antigravity: ~/.gemini/config/hooks.json' <<<"$out" \
   && grep -q '^WARN did not remove Claude: ~/.claude/settings.json' <<<"$out" \
   && grep -q '^WARN did not remove Codex: ~/.codex/hooks.json' <<<"$out" \
   && grep -q '^WARN kept code: ~/.config/z-agent/.code' <<<"$out" \
   && ! grep -q '^OK   no installed z-agent items to remove$' <<<"$out2"; then
  ok "--uninstall warns, keeps .code, and exits 1 when hooks cannot be removed"; else bad "kept .code rc=$rc/$rc2 $out"; fi
rm -f "$H/.claude/settings.json" "$H/.codex/hooks.json" "$H/.gemini/config/hooks.json"
out=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 0 ] && [ ! -L "$H/.config/z-agent/.code" ] \
   && grep -q '^FIX  removed code: ~/.config/z-agent/.code$' <<<"$out"; then
  ok "--uninstall removes .code once remaining hooks are gone"; else bad "cleanup after manual hook removal rc=$rc $out"; fi

# Partial removal still warns and keeps .code when an unmanaged reference remains
H=$S/unpartref; mkdir -p "$H/.gemini/antigravity"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1
jset "$H/.gemini/config/hooks.json" 'd["other"] = {"SessionStart": list(d["z-agent"]["SessionStart"])}'
out=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc=$?
if [ $rc -eq 1 ] && [ -L "$H/.config/z-agent/.code" ] \
   && grep -q '^FIX  removed Antigravity: ~/.gemini/config/hooks.json SessionStart hook$' <<<"$out" \
   && grep -q '^WARN did not remove Antigravity: ~/.gemini/config/hooks.json' <<<"$out" \
   && grep -q '^WARN kept code: ~/.config/z-agent/.code' <<<"$out" \
   && python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); assert "z-agent" not in d and "other" in d' "$H/.gemini/config/hooks.json"; then
  ok "--uninstall removes managed entry but keeps .code if another reference remains"; else bad "partial ref rc=$rc $out"; fi

# Pre-existing empty hook config files are preserved instead of deleted
H=$S/unempty; tools3 "$H"; mkdir -p "$H/.gemini/config"
good=1
for orig in '{}' '{}\n'; do
  printf "$orig" >"$H/.claude/settings.json"; cp "$H/.claude/settings.json" "$S/emp.0"
  printf "$orig" >"$H/.gemini/config/hooks.json"; cp "$H/.gemini/config/hooks.json" "$S/emp.ag0"
  rm -f "$H/.codex/hooks.json"
  HOME=$H "$BIN/ctx-install" >/dev/null 2>&1 || good=0
  HOME=$H "$BIN/ctx-install" --uninstall >/dev/null 2>&1 || good=0
  [ -f "$H/.claude/settings.json" ] && cmp -s "$S/emp.0" "$H/.claude/settings.json" || good=0
  [ -f "$H/.gemini/config/hooks.json" ] && cmp -s "$S/emp.ag0" "$H/.gemini/config/hooks.json" || good=0
  [ ! -e "$H/.codex/hooks.json" ] || good=0
done
printf '%s' '{ }' >"$H/.claude/settings.json"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1 || good=0
HOME=$H "$BIN/ctx-install" --uninstall >/dev/null 2>&1 || good=0
[ -f "$H/.claude/settings.json" ] \
  && python3 -c 'import json, sys; assert json.load(open(sys.argv[1])) == {}' "$H/.claude/settings.json" || good=0
printf '%s\n' '{"\u0068ooks": {"SessionStart": []}}' >"$H/.claude/settings.json"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1 || good=0
HOME=$H "$BIN/ctx-install" --uninstall >/dev/null 2>&1 || good=0
[ -f "$H/.claude/settings.json" ] \
  && python3 -c 'import json, sys; assert json.load(open(sys.argv[1])) == {}' "$H/.claude/settings.json" || good=0
# File created by install then replaced by user with {} is not deleted on uninstall
rm -f "$H/.claude/settings.json"
HOME=$H "$BIN/ctx-install" --tools claude >/dev/null 2>&1 || good=0
printf '{}\n' >"$H/.claude/settings.json"
HOME=$H "$BIN/ctx-install" --tools claude >/dev/null 2>&1 || good=0
HOME=$H "$BIN/ctx-install" --uninstall --tools claude >/dev/null 2>&1 || good=0
[ -f "$H/.claude/settings.json" ] && [ "$(cat "$H/.claude/settings.json")" = "{}" ] || good=0
if [ $good -eq 1 ]; then ok "--uninstall preserves pre-existing empty hook configs and deletes created ones"; else bad "empty hook config preserve"; fi

# CRLF hook config keeps CRLF line endings and restores original bytes on uninstall
H=$S/crlf; mkdir -p "$H/.claude"
python3 - "$H/.claude/settings.json" <<'EOF'
import sys
open(sys.argv[1], "wb").write(
    b'{\r\n  "a": 1,\r\n  "hooks": {\r\n    "SessionStart": [\r\n'
    b'      {"hooks": [{"type": "command", "command": "x"}]}\r\n    ]\r\n  }\r\n}\r\n'
)
EOF
cp "$H/.claude/settings.json" "$S/crlf.0"
HOME=$H "$BIN/ctx-install" >/dev/null 2>&1; rc1=$?
mixed=$(python3 -c 'import sys; b = open(sys.argv[1], "rb").read(); print(1 if b"\n" in b.replace(b"\r\n", b"") else 0)' "$H/.claude/settings.json")
HOME=$H "$BIN/ctx-install" --uninstall >/dev/null 2>&1; rc2=$?
if [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ "$mixed" = 0 ] && cmp -s "$S/crlf.0" "$H/.claude/settings.json"; then
  ok "preserves CRLF line endings and restores original bytes on uninstall"; else bad "crlf rc=$rc1/$rc2 mixed=$mixed"; fi

# Skill frontmatter and model-invocation policy
fm() { awk 'NR == 1 && $0 == "---" { f = 1; next } f && $0 == "---" { exit } f' "$SKILLS/$1/SKILL.md"; }
good=1
for n in $snames; do
  fm "$n" | grep -qx "name: $n" && fm "$n" | grep -q '^description: ' || good=0
done
for n in z-ctx-on z-str-init z-str-update; do
  fm "$n" | grep -qx 'disable-model-invocation: true' || good=0
  grep -A1 -x 'policy:' "$SKILLS/$n/agents/openai.yaml" 2>/dev/null | grep -qx '  allow_implicit_invocation: false' || good=0
done
for n in z-ctx-off z-ctx-archive z-ctx-restore z-ctx-prune z-str-next z-str-review z-str-check z-fix z-fix-fanout z-task-relay z-sync z-gauntlet-loop; do
  [ -f "$SKILLS/$n/SKILL.md" ] && ! fm "$n" | grep -q 'disable-model-invocation' || good=0
  ! grep -q 'allow_implicit_invocation: false' "$SKILLS/$n/agents/openai.yaml" 2>/dev/null || good=0
done
if [ $good -eq 1 ]; then ok "skill frontmatter and invocation policies"; else bad "skill frontmatter $(for n in $snames; do fm "$n"; done)"; fi

refs=$(for f in "$RULES"/*.md; do
  [ "$(basename "$f")" = README.md ] && continue
  grep -ho '~/.config/z-agent/.code/skills/[^` ]*' "$f"
done | sort -u)
good=1
for r in $refs; do [ -f "$root/${r#*/.code/}" ] || good=0; done
if [ -n "$refs" ] && [ $good -eq 1 ]; then ok "skill paths referenced in rules exist"; else bad "rule skill paths [$refs]"; fi

srefs=$(grep -hoE '~/.config/z-agent/.code/(prompts|skills)/[^` ,)]+' "$SKILLS"/*/SKILL.md | sed 's/\.$//' | sort -u)
good=1
for r in $srefs; do [ -f "$root/${r#*/.code/}" ] || good=0; done
if [ -n "$srefs" ] && [ $good -eq 1 ]; then ok "code paths referenced in skills exist"; else bad "skill code paths [$srefs]"; fi

brefs=$(grep -hoE '~/.config/z-agent/bin/[a-z0-9_-]+' "$RULES"/*.md "$RULES"/attached/*.md "$SKILLS"/*/SKILL.md | sort -u)
good=1
for r in $brefs; do [ -f "$root/bin/${r##*/}" ] || good=0; done
if [ -n "$brefs" ] && [ $good -eq 1 ]; then ok "bin command paths referenced in rules and skills exist"; else bad "bin command paths [$brefs]"; fi

# Standalone strategy rule is always_on and does not depend on ctx-start: skip.
if [ "$(head -1 "$RULES/agent_strategy.md" 2>/dev/null)" = "---" ] \
   && sed -n '2,3p' "$RULES/agent_strategy.md" | grep -qx 'trigger: always_on' \
   && ! grep -q 'ignore this file' "$RULES/agent_strategy.md"; then
  ok "agent_strategy.md is standalone and always_on"; else bad "agent_strategy.md header"; fi

# Directory README.md files under rules/ and skills/ must never be installed or overwrite user README.md files.
H=$S/docskip; tools3 "$H"
mkdir -p "$H/.claude/rules" "$H/.claude/skills"
printf 'keep-rule-doc\n' > "$H/.claude/rules/README.md"
printf 'keep-skill-doc\n' > "$H/.claude/skills/README.md"
out=$(HOME=$H "$BIN/ctx-install" --with strategy 2>&1); rc1=$?
out2=$(HOME=$H "$BIN/ctx-install" --check 2>&1); rc2=$?
good=1
[ -f "$RULES/README.md" ] && [ -f "$SKILLS/README.md" ] || good=0
for p in .gemini/config/rules/README.md .codex/rules/README.md \
         .gemini/config/skills/README.md .agents/skills/README.md; do
  [ ! -e "$H/$p" ] && [ ! -L "$H/$p" ] || good=0
done
[ -f "$H/.claude/rules/README.md" ] && [ ! -L "$H/.claude/rules/README.md" ] \
  && [ "$(cat "$H/.claude/rules/README.md")" = "keep-rule-doc" ] || good=0
[ -f "$H/.claude/skills/README.md" ] && [ ! -L "$H/.claude/skills/README.md" ] \
  && [ "$(cat "$H/.claude/skills/README.md")" = "keep-skill-doc" ] || good=0
! grep -q 'README\.md' "$H/.codex/AGENTS.md" || good=0
out3=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc3=$?
[ -f "$H/.claude/rules/README.md" ] && [ "$(cat "$H/.claude/rules/README.md")" = "keep-rule-doc" ] || good=0
[ -f "$H/.claude/skills/README.md" ] && [ "$(cat "$H/.claude/skills/README.md")" = "keep-skill-doc" ] || good=0
if [ $rc1 -eq 0 ] && [ $rc2 -eq 0 ] && [ $rc3 -eq 0 ] && [ $good -eq 1 ]; then
  ok "ignores README.md under rules/ and skills/ and preserves user README.md files"; else bad "readme skip rc=$rc1/$rc2/$rc3 $out $out2 $out3"; fi

# The attached protocol under rules/attached/ is read through ctx-start, so it is never linked into tools.
H=$S/attached; tools3 "$H"
out=$(HOME=$H "$BIN/ctx-install" 2>&1); rc1=$?
good=1
[ -f "$RULES/attached/agent_context.md" ] || good=0
[ -L "$H/.config/z-agent/bin" ] && [ "$(readlink "$H/.config/z-agent/bin")" = ".code/bin" ] || good=0
for d in .gemini/config/rules .claude/rules .codex/rules; do
  [ ! -e "$H/$d/attached" ] && [ ! -L "$H/$d/attached" ] && [ -L "$H/$d/agent_context.md" ] || good=0
done
! grep -q 'attached' "$H/.codex/AGENTS.md" || good=0
grep -qF '`~/.config/z-agent/.code/rules/attached/agent_context.md`' "$RULES/agent_context.md" || good=0
out_u=$(HOME=$H "$BIN/ctx-install" --uninstall 2>&1); rc_u=$?
[ ! -e "$H/.config/z-agent/bin" ] && [ ! -L "$H/.config/z-agent/bin" ] || good=0
if [ $rc1 -eq 0 ] && [ $rc_u -eq 0 ] && [ $good -eq 1 ]; then
  ok "rules/attached/ is never linked, ~/.config/z-agent/bin links to .code/bin and uninstalls cleanly"; else bad "attached/bin rc=$rc1/$rc_u $out $out_u"; fi

echo "pass=$pass fail=$fail"
[ $fail -eq 0 ]
