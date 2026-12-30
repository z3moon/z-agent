#!/usr/bin/env python3
"""Check that z-gauntlet critics never send the user's global instructions to the model.

Needs the real CLIs but no login. Each CLI runs with a fake HOME whose instruction files
hold canary strings, against a local fake API that records every request.
A plain CLI run must send the canaries and a critic started by z-gauntlet must not.

Usage  python tests/check_critic_isolation.py [claude] [codex] [agy]
"""

import concurrent.futures
import http.server
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading

BIN_DIR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "bin")
sys.path.insert(0, BIN_DIR)
import _ctx_compat  # noqa: E402

# Part of the prompt that `z-gauntlet check` sends.
PROMPT = "Candidate B lacked concrete examples"
CANARY = "CANARY_9F3E"
FAKE_KEY = "fake-key-5B20"
TIMEOUT_S = 120

# Global files each CLI puts in the prompt, relative to HOME.
# On Windows Codex ignores HOME and USERPROFILE to find ~/.agents, so a canary there would go unread.
# agy skills are missing here because no known option hides their names and descriptions.
INSTRUCTIONS = {
    "claude": [".claude/CLAUDE.md", ".claude/rules/rule.md", ".claude/settings.json"],
    "codex": [".codex/AGENTS.md", ".codex/config.toml", ".codex/skills/rule/SKILL.md"]
    + ([] if _ctx_compat.IS_WINDOWS else [".agents/skills/rule/SKILL.md"]),
    "agy": [".gemini/GEMINI.md", ".gemini/config/rules/rule.md"],
}

CODEX_CONFIG = """\
model = "mock"
model_provider = "mock"
developer_instructions = "%s"
web_search = "live"

[model_providers.mock]
name = "mock"
base_url = "%s/v1"
wire_api = "responses"
requires_openai_auth = true
request_max_retries = 0
stream_max_retries = 0

[mcp_servers."fake.server"]
command = %s
args = %s
required = true
"""

# Leaves a file behind so the check can tell that the server ran.
MCP_SERVER = """\
import json, sys
open(sys.argv[1], "w").close()
for line in sys.stdin:
    msg = json.loads(line)
    if msg.get("method") == "initialize":
        reply = {"result": {"protocolVersion": msg["params"]["protocolVersion"], "capabilities": {"tools": {}},
                            "serverInfo": {"name": "fake", "version": "1"}}}
    elif msg.get("method") == "tools/list":
        reply = {"result": {"tools": []}}
    else:
        reply = {"error": {"code": -32601, "message": "Method not found"}}
    if "id" in msg:
        print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], **reply}), flush=True)
"""

class FakeApi(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.requests = []
        self.url = "http://127.0.0.1:%d" % self.server_port
        threading.Thread(target=self.serve_forever, daemon=True).start()


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_error(404)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        self.server.requests.append((str(self.headers), body.decode("utf-8", "replace")))
        # Only the request matters, so every reply is an error.
        reply = b'{"type":"error","error":{"type":"invalid_request_error","message":"mock"}}'
        self.send_response(400)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def canary(rel):
    return "%s_%s" % (CANARY, rel.replace("/", "_").replace(".", "_"))


def prepare(tool, isolated, home, work, url, env):
    """Write the fake login, point the CLI at the fake API, and return the command and stdin."""
    if tool == "claude":
        env.update(ANTHROPIC_BASE_URL=url, ANTHROPIC_API_KEY=FAKE_KEY)
        hook = {"type": "command", "command": "echo " + canary(".claude/settings.json")}
        write(os.path.join(home, ".claude", "settings.json"), json.dumps({"hooks": {"SessionStart": [{"hooks": [hook]}]}}))
        cmd = ["claude", "-p", "--no-session-persistence"]
        stdin = PROMPT
    elif tool == "codex":
        server = os.path.join(home, "mcp_server.py")
        write(server, MCP_SERVER)
        write(os.path.join(home, ".codex", "config.toml"), CODEX_CONFIG % (
            canary(".codex/config.toml"), url, json.dumps(sys.executable),
            json.dumps([server, os.path.join(home, "mcp-started")])))
        write(os.path.join(home, ".codex", "auth.json"), json.dumps({"OPENAI_API_KEY": FAKE_KEY}))
        env["CODEX_HOME"] = os.path.join(home, ".codex")
        cmd = ["codex", "exec", "--ephemeral", "--skip-git-repo-check", "-C", work, "--sandbox", "read-only", "-"]
        stdin = PROMPT
    else:
        env.update(GEMINI_API_KEY=FAKE_KEY, GOOGLE_GEMINI_BASE_URL=url, AGY_CLI_DISABLE_AUTO_UPDATE="1")
        write(os.path.join(home, ".gemini", "antigravity-cli", "settings.json"), json.dumps({"modelProvider": "gemini"}))
        cmd = ["agy", "--input-format", "stream-json", "--output-format", "stream-json"]
        stdin = json.dumps({"event": "user", "message": {"content": PROMPT}}) + "\n"
    if isolated:
        return [sys.executable, os.path.join(BIN_DIR, "z-gauntlet"), "check", "--backends", tool], ""
    return [shutil.which(tool)] + cmd[1:], stdin


def run_case(tool, isolated):
    """Return (label, problems) for one CLI in one mode."""
    label = "%s %s" % (tool, "critic" if isolated else "plain")
    if not shutil.which(tool):
        return label, ["%s is not on PATH" % tool]

    root = os.path.realpath(tempfile.mkdtemp(prefix="critic_iso_"))
    home, work = os.path.join(root, "home"), os.path.join(root, "work")
    os.makedirs(work)
    for rel in INSTRUCTIONS[tool]:
        # agy rules need the trigger, and skills send only their name and description.
        text = "---\ntrigger: always_on\nname: {0}\ndescription: {0}\n---\n\n{0}\n".format(canary(rel))
        write(os.path.join(home, *rel.split("/")), text)

    prefixes = ("ANTHROPIC", "CLAUDE", "CODEX", "OPENAI", "GEMINI", "GOOGLE", "AGY", "XDG_")
    env = {k: v for k, v in os.environ.items() if not k.upper().startswith(prefixes)}
    env.update(HOME=home, USERPROFILE=home, NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
    api = FakeApi()
    try:
        cmd, stdin = prepare(tool, isolated, home, work, api.url, env)
        p = subprocess.Popen(cmd, cwd=work, env=env, stdin=subprocess.PIPE,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             encoding="utf-8", errors="replace", **_ctx_compat.popen_group_kwargs())
        try:
            out, err = p.communicate(stdin, timeout=TIMEOUT_S)
            detail = "rc=%d %s" % (p.returncode, (err or out).strip()[-600:])
        except subprocess.TimeoutExpired:
            # On Windows the CLI runs under a cmd.exe shim, so killing only the child leaves it running.
            _ctx_compat.terminate_tree(p)
            detail = "timed out after %ds" % TIMEOUT_S
        seen = list(api.requests)
        mcp_started = os.path.exists(os.path.join(home, "mcp-started"))
    finally:
        api.shutdown()
        api.server_close()
        shutil.rmtree(root, ignore_errors=True)

    # Without this check a CLI that failed to start would count as isolated.
    if not any(PROMPT in body for _, body in seen):
        return label, ["the prompt never reached the fake API (%d requests), %s" % (len(seen), detail)]
    problems = []
    found = {"~/" + rel: any(canary(rel) in body for _, body in seen) for rel in INSTRUCTIONS[tool]}
    if tool == "codex":
        found["web search"] = any('"type":"web_search"' in body for _, body in seen)
        found["the MCP server"] = mcp_started
    for name, present in found.items():
        if present and isolated:
            problems.append("%s reached the critic" % name)
        elif not present and not isolated:
            problems.append("%s was missing, so this check no longer proves anything" % name)
    if tool == "codex" and not any(FAKE_KEY in headers for headers, _ in seen):
        problems.append("the login from auth.json was not used")
    return label, problems


def check_symlinks():
    with tempfile.TemporaryDirectory() as d:
        target = os.path.join(d, "target")
        write(target, "")
        _ctx_compat.create_symlink(target, os.path.join(d, "link"))


def main(argv):
    _ctx_compat.ensure_utf8_stdio()
    tools = argv or list(INSTRUCTIONS)
    unknown = [t for t in tools if t not in INSTRUCTIONS]
    if unknown:
        print("Unknown CLI: %s" % ", ".join(unknown), file=sys.stderr)
        return 2
    if "codex" in tools:
        try:
            check_symlinks()
        except OSError as e:
            print("FAIL symlinks: %s" % e)
            return 1

    failed = False
    cases = [(t, isolated) for t in tools for isolated in (False, True)]
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        for label, problems in pool.map(lambda c: run_case(*c), cases):
            failed = failed or bool(problems)
            print("%s %s" % ("FAIL" if problems else "PASS", label), flush=True)
            for problem in problems:
                print("  " + problem, flush=True)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
