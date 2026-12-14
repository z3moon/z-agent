"""Decide whether a tool call publishes externally, for the PreToolUse publish guard in ctx-hook.

Targets are the built-in patterns below plus drop-in lists in ~/.config/z-agent/publish.d/*.json:

  {"commands": ["<regex searched anywhere in a shell command>", ...],
   "mcp": [{"server": "<regex>", "tool": "<regex>"}, ...]}

MCP server and tool regexes must match the whole name. Shell regexes match anywhere, so wrapped
commands (bash -c, &&) are caught, but a publish hidden inside a script is not.
The guard never allows a call. It returns ask, force_ask, or deny for targets, or nothing.
"""
import glob
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402

BUILTIN_COMMANDS = (
    r"\bgit(?i:\.exe)?(\s+(-[Cc]|--git-dir|--work-tree|--namespace)(\s+|=)(\S*\"[^\"]*\"\S*|\S*'[^']*'\S*|\S+)|\s+-\S+)*"
    r"\s+(push|send-email|subtree\s+push)\b",
    r"\bgh(?i:\.exe)?\s+pr\s+(create|merge|comment|review|close|edit|reopen|ready|lock|unlock)\b",
    r"\bgh(?i:\.exe)?\s+issue\s+(create|comment|close|edit|reopen|delete|transfer|lock|unlock|pin|unpin|develop)\b",
    r"\bgh(?i:\.exe)?\s+release\s+(create|edit|delete|upload)\b",
    r"\bgh(?i:\.exe)?\s+(repo\s+(create|edit|delete|rename|archive|fork)|gist\s+(create|edit|delete)"
    r"|label\s+(create|edit|delete)|workflow\s+run|run\s+(rerun|cancel)|(secret|variable)\s+(set|delete))\b",
    # gh api switches to POST when given fields, so fields count as a write too.
    r"\bgh(?i:\.exe)?\s+api\b[^;&|\n]*(\s(-X|--method)[=\s]*(POST|PUT|PATCH|DELETE)\b|\s(-[fF]|--field|--raw-field|--input)\b)",
)


def dropin_dir():
    return os.path.join(_ctx_compat.home_dir(), ".config", "z-agent", "publish.d")


def load_dropins():
    """Return (commands, mcp, errors) from publish.d. Broken files are skipped and listed in errors."""
    commands, mcp, errors = [], [], []
    for path in sorted(glob.glob(os.path.join(dropin_dir(), "*.json"))):
        name = os.path.basename(path)
        try:
            with open(path, encoding="utf-8-sig") as f:
                data = json.load(f)
            if not isinstance(data, dict) or set(data) - {"commands", "mcp"}:
                raise ValueError("top level must be an object with only commands and mcp")
            cmds = data.get("commands", [])
            entries = data.get("mcp", [])
            if not isinstance(cmds, list) or not all(isinstance(c, str) for c in cmds):
                raise ValueError("commands must be a list of strings")
            if not isinstance(entries, list) or not all(
                    isinstance(e, dict) and set(e) == {"server", "tool"}
                    and all(isinstance(v, str) for v in e.values()) for e in entries):
                raise ValueError("mcp must be a list of {server, tool} string objects")
            cmd_res = [re.compile(c) for c in cmds]
            mcp_res = [(re.compile(e["server"]), re.compile(e["tool"])) for e in entries]
        except (OSError, ValueError, re.error) as e:
            errors.append("%s: %s" % (name, e))
            continue
        commands.extend(cmd_res)
        mcp.extend(mcp_res)
    return commands, mcp, errors


def _call(tool, data):
    """Return ('shell', command) or ('mcp', server, name, arguments) for the tool call in data, or None."""
    if tool == "antigravity":
        call = data.get("toolCall") or {}
        name, args = call.get("name"), call.get("args") or {}
        if name == "run_command":
            return "shell", args.get("CommandLine")
        if name == "call_mcp_tool":
            return "mcp", args.get("ServerName"), args.get("ToolName"), args.get("Arguments")
        return None
    # Claude and Codex share tool_name / tool_input. MCP tools are mcp__<server>__<tool>.
    name, args = data.get("tool_name"), data.get("tool_input") or {}
    if name in ("Bash", "PowerShell"):
        return "shell", args.get("command")
    if isinstance(name, str) and name.startswith("mcp__") and "__" in name[5:]:
        server, tool_name = name[5:].split("__", 1)
        return "mcp", server, tool_name, args
    return None


def target(tool, data):
    """Return a description of the publish target with its full text, or None when not a target."""
    call = _call(tool, data)
    if not call:
        return None
    commands, mcp, _ = load_dropins()
    if call[0] == "shell":
        cmd = call[1]
        if not isinstance(cmd, str):
            return None
        if any(re.search(p, cmd) for p in BUILTIN_COMMANDS) or any(p.search(cmd) for p in commands):
            return "Shell command:\n%s" % cmd
        return None
    _, server, name, args = call
    if not isinstance(server, str) or not isinstance(name, str):
        return None
    if not any(s.fullmatch(server) and t.fullmatch(name) for s, t in mcp):
        return None
    if isinstance(args, str):
        try:
            args = json.loads(args)
        except ValueError:
            pass
    body = json.dumps(args, indent=2, ensure_ascii=False) if args is not None else "(no arguments)"
    return "MCP tool %s / %s\nArguments:\n%s" % (server, name, body)


def output(tool, data, value):
    """Return the hook stdout for a call, or '' to make no decision."""
    if value == "off":
        return ""
    desc = target(tool, data)
    if not desc:
        return ""
    if value == "deny":
        # Deny still works under --dangerously-skip-permissions, which auto-approves any prompt.
        reason = ("z-agent publish_confirm=deny blocked this external publishing call. Do not retry it or route it "
                  "through another command, script, or tool. Show the user the target and the full text below "
                  "and let them run it themselves.\n\n%s" % desc)
        if tool == "antigravity":
            return json.dumps({"decision": "deny", "reason": reason}, ensure_ascii=False)
        if tool == "claude":
            return json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                      "permissionDecisionReason": reason}}, ensure_ascii=False)
        return ""
    reason = ("z-agent publish_confirm=%s. This call looks like external publishing. "
              "Check the target and the full text before allowing it.\n\n%s" % (value, desc))
    if tool == "antigravity":
        return json.dumps({"decision": value, "reason": reason}, ensure_ascii=False)
    if tool == "claude":
        # Claude has no force_ask, and its ask always prompts.
        return json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "ask",
                                                  "permissionDecisionReason": reason}}, ensure_ascii=False)
    # Codex PreToolUse has no ask decision yet, so it gets no decision.
    return ""
