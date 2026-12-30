#!/usr/bin/env python3
"""Cross-platform end-to-end test suite for z-agent (Windows 11, Linux, macOS)."""

import datetime
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN_DIR = os.path.join(REPO_ROOT, "bin")
if BIN_DIR not in sys.path:
    sys.path.insert(0, BIN_DIR)

import _ctx_compat  # noqa: E402
import _ctx_core  # noqa: E402


def _rmtree(path):
    """Remove a directory tree including read-only .git objects on Windows."""
    if not os.path.exists(path) and not _ctx_compat.is_link(path):
        return

    def onerror(func, p, _exc):
        try:
            os.chmod(p, stat.S_IWRITE | stat.S_IREAD)
            func(p)
        except OSError:
            pass

    shutil.rmtree(path, onerror=onerror)


def _git(args, cwd=None, env=None, check=True):
    p = subprocess.run(
        ["git"] + list(args),
        cwd=cwd,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        encoding="utf-8",
        errors="replace",
    )
    if check and p.returncode != 0:
        raise AssertionError("git %s failed (%d)\nstdout=%s\nstderr=%s" % (args, p.returncode, p.stdout, p.stderr))
    return p


def _init_git_repo(path, env, branch="main"):
    os.makedirs(path, exist_ok=True)
    _git(["init", "-b", branch], cwd=path, env=env)
    _git(["config", "user.name", "Test User"], cwd=path, env=env)
    _git(["config", "user.email", "test@example.com"], cwd=path, env=env)
    _git(["config", "commit.gpgsign", "false"], cwd=path, env=env)
    with open(os.path.join(path, "README.md"), "w", encoding="utf-8", newline="\n") as f:
        f.write("# repo\n")
    _git(["add", "README.md"], cwd=path, env=env)
    _git(["commit", "-m", "init"], cwd=path, env=env)


def _make_base_env(home):
    env = os.environ.copy()
    env["HOME"] = home
    if _ctx_compat.IS_WINDOWS:
        env["USERPROFILE"] = home
    for k in (
        "Z_AGENT_CONTEXT",
        "Z_AGENT_STRATEGY",
        "Z_AGENT_CONFIG",
        "ANTIGRAVITY_CONVERSATION_ID",
        "CLAUDE_CODE_SESSION_ID",
        "CODEX_THREAD_ID",
        "HERDR_ENV",
        "ORCA_WORKSPACE_ID",
        "ORCA_ROOT",
        "ORCA_WORKSPACE_NAME",
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_COMMON_DIR",
        "GIT_INDEX_FILE",
    ):
        env.pop(k, None)
    return env


def _run_bin(name, args, env, cwd=None, stdin_text=None, timeout=30):
    cmd = [sys.executable, os.path.join(BIN_DIR, name)] + list(args)
    return subprocess.run(
        cmd,
        cwd=cwd,
        env=env,
        input=stdin_text,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    )


class IsolatedTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="zagent_pytest_")
        self.home = os.path.join(self.tmp, "home")
        os.makedirs(self.home, exist_ok=True)
        self.env = _make_base_env(self.home)
        _ctx_compat.write_text_lf(
            os.path.join(self.home, ".gitconfig"),
            "[user]\n\tname = Test User\n\temail = test@example.com\n[commit]\n\tgpgsign = false\n",
        )
        # Temp clone isolates .context and .strategy symlinks from the live repo.
        self.code = os.path.join(self.tmp, "code")
        os.makedirs(self.code, exist_ok=True)
        for item in ("bin", "prompts", "rules", "skills", ".githooks", "AGENTS.md", "SETUP.md"):
            src = os.path.join(REPO_ROOT, item)
            dst = os.path.join(self.code, item)
            if os.path.isdir(src):
                shutil.copytree(src, dst, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
            elif os.path.isfile(src):
                shutil.copy2(src, dst)
        for name in os.listdir(REPO_ROOT):
            if name.startswith("_template_"):
                src = os.path.join(REPO_ROOT, name)
                dst = os.path.join(self.code, name)
                if os.path.isdir(src):
                    shutil.copytree(src, dst)
                else:
                    shutil.copy2(src, dst)
        _init_git_repo(self.code, self.env)
        self.ctx_repo = os.path.join(self.tmp, "ctx-data")
        self.strat_repo = os.path.join(self.tmp, "strat-data")
        self.env["Z_AGENT_CONTEXT"] = self.ctx_repo
        self.env["Z_AGENT_STRATEGY"] = self.strat_repo

    def tearDown(self):
        _rmtree(self.tmp)

    def run_code_bin(self, name, args=(), cwd=None, stdin_text=None, env=None, timeout=30):
        use_env = self.env if env is None else env
        cmd = [sys.executable, os.path.join(self.code, "bin", name)] + list(args)
        return subprocess.run(
            cmd,
            cwd=cwd,
            env=use_env,
            input=stdin_text,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
        )


class CompatTests(IsolatedTestCase):
    def test_cross_process_lock_blocks_second_holder(self):
        lock_file = os.path.join(self.tmp, "test.lock")
        ready_file = os.path.join(self.tmp, "ready")
        holder_code = (
            "import os, sys, time\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import _ctx_compat\n"
            "with _ctx_compat.file_lock(sys.argv[2]):\n"
            "    open(sys.argv[3], 'w').write('ok')\n"
            "    time.sleep(0.5)\n"
        )
        p = subprocess.Popen([sys.executable, "-c", holder_code, BIN_DIR, lock_file, ready_file])
        try:
            deadline = time.monotonic() + 5.0
            while not os.path.exists(ready_file) and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(os.path.exists(ready_file))
            t0 = time.monotonic()
            with _ctx_compat.file_lock(lock_file):
                waited = time.monotonic() - t0
            self.assertGreaterEqual(waited, 0.25)
        finally:
            p.wait(timeout=10)

    def test_pid_alive_and_terminate_tree(self):
        self.assertTrue(_ctx_compat.pid_alive(os.getpid()))
        child_pid_file = os.path.join(self.tmp, "grandchild.pid")
        parent_code = (
            "import subprocess, sys, time; "
            "g = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)']); "
            "open(sys.argv[1], 'w').write(str(g.pid)); "
            "time.sleep(60)"
        )
        p = subprocess.Popen(
            [sys.executable, "-c", parent_code, child_pid_file],
            **_ctx_compat.popen_group_kwargs(),
        )
        try:
            deadline = time.monotonic() + 5.0
            while not os.path.exists(child_pid_file) and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(os.path.exists(child_pid_file))
            gpid = int(open(child_pid_file, encoding="utf-8").read().strip())
            self.assertTrue(_ctx_compat.pid_alive(p.pid))
            self.assertTrue(_ctx_compat.pid_alive(gpid))
            _ctx_compat.terminate_tree(p)
            p.wait(timeout=5)
            deadline = time.monotonic() + 5.0
            while _ctx_compat.pid_alive(gpid) and time.monotonic() < deadline:
                time.sleep(0.05)
            self.assertFalse(_ctx_compat.pid_alive(gpid))
        finally:
            if p.poll() is None:
                _ctx_compat.terminate_tree(p)

    def test_symlinks_and_path_helpers(self):
        target_dir = os.path.join(self.tmp, "target_dir")
        os.makedirs(target_dir)
        target_file = os.path.join(target_dir, "a.txt")
        _ctx_compat.write_text_lf(target_file, "hello\n")

        link_file = os.path.join(self.tmp, "file_link")
        link_dir = os.path.join(self.tmp, "dir_link")
        _ctx_compat.create_symlink(target_file, link_file)
        _ctx_compat.create_symlink(target_dir, link_dir)

        self.assertTrue(_ctx_compat.is_link(link_file))
        self.assertTrue(_ctx_compat.is_link(link_dir))
        self.assertTrue(_ctx_compat.same_path(link_file, target_file))
        self.assertTrue(_ctx_compat.same_path(link_dir, target_dir))

        target_file2 = os.path.join(target_dir, "b.txt")
        _ctx_compat.write_text_lf(target_file2, "world\n")
        _ctx_compat.replace_symlink(target_file2, link_file)
        self.assertEqual(open(link_file, encoding="utf-8").read(), "world\n")

        _ctx_compat.remove_link(link_file)
        _ctx_compat.remove_link(link_dir)
        self.assertFalse(os.path.exists(link_file))
        self.assertFalse(os.path.exists(link_dir))

        self.assertEqual(_ctx_compat.posix_relpath(target_file, self.tmp), "target_dir/a.txt")


class SetupInstallAndShimsTests(IsolatedTestCase):
    def test_setup_install_check_shims_and_uninstall(self):
        env = dict(self.env)
        env.pop("Z_AGENT_CONTEXT", None)
        env.pop("Z_AGENT_STRATEGY", None)

        for d in (".gemini/config", ".claude", ".codex"):
            os.makedirs(os.path.join(self.home, d), exist_ok=True)
        claude_settings = os.path.join(self.home, ".claude", "settings.json")
        orig_settings = '{\n  "custom": true\n}\n'
        _ctx_compat.write_text_lf(claude_settings, orig_settings)

        p = self.run_code_bin(
            "ctx-setup",
            [
                "--context", self.ctx_repo,
                "--strategy", self.strat_repo,
                "--reply-lang", "en",
                "--context-lang", "ko",
                "--publish-confirm", "ask",
                "--install",
                "--with", "strategy",
            ],
            env=env,
        )
        self.assertEqual(p.returncode, 0, p.stdout + "\n" + p.stderr)
        self.assertTrue(_ctx_compat.is_link(os.path.join(self.code, ".context")))
        self.assertTrue(_ctx_compat.is_link(os.path.join(self.code, ".strategy")))
        self.assertTrue(_ctx_compat.is_link(os.path.join(self.home, ".config", "z-agent", ".code")))

        bin_entry = os.path.join(self.home, ".config", "z-agent", "bin")
        if _ctx_compat.IS_WINDOWS:
            self.assertTrue(os.path.isdir(bin_entry) and not _ctx_compat.is_link(bin_entry))
            self.assertTrue(os.path.isfile(os.path.join(bin_entry, "ctx-start.cmd")))
            self.assertTrue(os.path.isfile(os.path.join(bin_entry, "z-fanout.cmd")))
            self.assertTrue(os.path.isfile(os.path.join(bin_entry, "z-gauntlet.cmd")))
            self.assertFalse(os.path.exists(os.path.join(bin_entry, "ctx-start")))
        else:
            self.assertTrue(_ctx_compat.is_link(bin_entry))
            self.assertEqual(_ctx_compat.read_link(bin_entry), ".code/bin")

        cs_data = json.loads(open(claude_settings, encoding="utf-8").read())
        pre_matchers = [e.get("matcher", "") for e in cs_data["hooks"]["PreToolUse"]]
        self.assertTrue(any("PowerShell" in m for m in pre_matchers), pre_matchers)

        p_chk = self.run_code_bin("ctx-install", ["--check"], env=env)
        self.assertEqual(p_chk.returncode, 0, p_chk.stdout + "\n" + p_chk.stderr)

        if _ctx_compat.IS_WINDOWS:
            ps = subprocess.run(
                ["powershell", "-NoProfile", "-Command", "~/.config/z-agent/bin/ctx-config"],
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                encoding="utf-8",
                errors="replace",
                timeout=20,
            )
            self.assertEqual(ps.returncode, 0, ps.stdout + "\n" + ps.stderr)
            self.assertIn("English (global)", ps.stdout)
            self.assertIn("Korean (global)", ps.stdout)
            self.assertIn("ask (global only)", ps.stdout)

        p_un = self.run_code_bin("ctx-install", ["--uninstall"], env=env)
        self.assertEqual(p_un.returncode, 0, p_un.stdout + "\n" + p_un.stderr)
        self.assertEqual(open(claude_settings, encoding="utf-8").read(), orig_settings)
        self.assertFalse(os.path.exists(bin_entry) or _ctx_compat.is_link(bin_entry))
        self.assertFalse(os.path.exists(os.path.join(self.home, ".config", "z-agent", ".code")))
        self.assertTrue(os.path.isfile(os.path.join(self.home, ".config", "z-agent", "config.json")))


class WorktreeAndDirLifecycleTests(IsolatedTestCase):
    def setUp(self):
        super().setUp()
        _init_git_repo(self.ctx_repo, self.env)
        self.app_repo = os.path.join(self.home, "dev", "sample-app")
        _init_git_repo(self.app_repo, self.env)
        _git(["config", "core.hooksPath", os.path.join(self.code, ".githooks")], cwd=self.ctx_repo, env=self.env)

    def test_worktree_end_to_end_including_precommit_backlog_archive_restore(self):
        wt_path = os.path.join(self.tmp, "wt-feat-42")
        _git(["worktree", "add", "-b", "feat/42-cache", wt_path, "main"], cwd=self.app_repo, env=self.env)

        p_start = self.run_code_bin("ctx-start", ["--session", "sess-win-1"], cwd=wt_path)
        self.assertEqual(p_start.returncode, 0, p_start.stdout + "\n" + p_start.stderr)
        self.assertIn("HANDOFF.md", p_start.stdout)
        self.assertIn("agent_context.md", p_start.stdout)
        self.assertTrue(_ctx_compat.is_link(os.path.join(wt_path, ".z-context")))

        p_res = self.run_code_bin("ctx-resolve", ["--json"], cwd=wt_path)
        self.assertEqual(p_res.returncode, 0, p_res.stderr)
        info = json.loads(p_res.stdout)
        ctx_dir = info["ctx_dir"]
        ws_dir = info["ws_dir"]
        self.assertEqual(info["mode"], "worktree")
        self.assertTrue(os.path.isfile(os.path.join(ctx_dir, "HANDOFF.md")))

        lessons_dir = os.path.join(ws_dir, "_lessons")
        os.makedirs(lessons_dir, exist_ok=True)
        os_name = "windows" if _ctx_compat.IS_WINDOWS else ("darwin" if sys.platform == "darwin" else "linux")
        probe_path = os.path.join(self.tmp, "probe.txt")
        _ctx_compat.write_text_lf(probe_path, "ok\n")
        _ctx_compat.write_text_lf(
            os.path.join(lessons_dir, "L1-env.md"),
            "---\n"
            "id: L1\n"
            "applies_if:\n"
            "  - os: %s\n"
            "  - host_has: %s\n"
            "observed: [wt-feat-42]\n"
            "confirmed: 2026-04-01\n"
            "---\n\n"
            "# Host probe\n\n"
            "Always run unit tests.\n" % (os_name, probe_path),
        )
        p_les = self.run_code_bin("ctx-lessons", cwd=wt_path)
        self.assertEqual(p_les.returncode, 0, p_les.stderr)
        self.assertIn("Host probe", p_les.stdout)
        self.assertIn("Always run unit tests.", p_les.stdout)

        today = datetime.date.today().strftime("%Y-%m-%d")
        hist_file = os.path.join(ctx_dir, "history", "%s-win-port.md" % today)
        _ctx_compat.write_text_lf(
            hist_file,
            "# %s — Port work\n\n"
            "## ✓ Decision: D1 Use stdlib only\n\n"
            "- Decider: user\n"
            "- Context: Need zero external dependencies.\n"
            "> Keep stdlib only.\n"
            "- Rationale: Easy install.\n"
            "- Alternatives: Third-party wheel.\n"
            "- Cost: Small wrapper code.\n\n"
            "## ★ Impact: Native port shipped\n\n"
            "- KR: KR100\n"
            "- Change: Measured\n"
            "- Evidence: tests passed 100%%\n" % today,
        )
        handoff_path = os.path.join(ctx_dir, "HANDOFF.md")
        h_text = open(handoff_path, encoding="utf-8").read()
        h_text = h_text.replace(
            "## Confirmed Decisions",
            "## Confirmed Decisions\n- D1 Use stdlib only → [%s](history/%s-win-port.md)" % (today, today),
        )
        _ctx_compat.write_text_lf(handoff_path, h_text)
        _ctx_compat.write_text_lf(
            os.path.join(ctx_dir, "TODO.md"),
            "# TODO\n\n## In Progress\n- [ ] Finish verification\n",
        )

        p_save = self.run_code_bin("ctx-save", ["record decision and impact"], cwd=wt_path)
        self.assertEqual(p_save.returncode, 0, p_save.stdout + "\n" + p_save.stderr)

        p_dec = self.run_code_bin("ctx-decide", cwd=wt_path)
        self.assertEqual(p_dec.returncode, 0, p_dec.stdout + "\n" + p_dec.stderr)
        self.assertIn("next ID: D2", p_dec.stdout)

        p_imp = self.run_code_bin("ctx-impact", ["--by", "kr"], cwd=wt_path)
        self.assertEqual(p_imp.returncode, 0, p_imp.stderr)
        self.assertIn("KR100", p_imp.stdout)

        # Git for Windows runs .githooks/pre-commit via its bundled bash.
        big_file = os.path.join(ctx_dir, "workfiles", "huge.bin")
        with open(big_file, "wb") as f:
            f.write(b"0" * (5 * 1024 * 1024 + 1024))
        p_big = self.run_code_bin("ctx-save", ["should fail"], cwd=wt_path)
        self.assertNotEqual(p_big.returncode, 0, "pre-commit hook should reject >5MB file")
        self.assertIn("5MB", p_big.stdout + p_big.stderr)
        os.remove(big_file)
        _git(["reset", "HEAD", "--", "."], cwd=self.ctx_repo, env=self.env, check=False)

        bl_dir = os.path.join(ws_dir, "_backlog")
        os.makedirs(bl_dir, exist_ok=True)
        _ctx_compat.write_text_lf(
            os.path.join(bl_dir, "B1-task.md"),
            "---\nid: B1\npriority: P1\nstatus: open\nchecked: %s\n---\n# First task\n" % today,
        )
        _ctx_compat.write_text_lf(
            os.path.join(bl_dir, "B2-badlink.md"),
            "---\nid: B2\npriority: P2\nstatus: open\nchecked: %s\n---\n# Bad link\nSee C:\\Users\\secret\\a.txt\n" % today,
        )
        p_bl = self.run_code_bin("ctx-backlog", cwd=wt_path)
        self.assertEqual(p_bl.returncode, 0, p_bl.stderr)
        self.assertIn("machine-local path", p_bl.stdout)

        p_take = self.run_code_bin("ctx-backlog", ["take", "B1"], cwd=wt_path)
        self.assertEqual(p_take.returncode, 0, p_take.stdout + "\n" + p_take.stderr)
        self.assertTrue(os.path.isfile(os.path.join(ctx_dir, "B1-task.md")))
        self.assertFalse(os.path.exists(os.path.join(bl_dir, "B1-task.md")))

        p_drop = self.run_code_bin("ctx-backlog", ["drop", "B2", "obsolete"], cwd=wt_path)
        self.assertEqual(p_drop.returncode, 0, p_drop.stdout + "\n" + p_drop.stderr)
        self.assertTrue(os.path.isfile(os.path.join(ws_dir, "_archive", "_dropped", "B2-badlink.md")))

        p_prom = self.run_code_bin("ctx-promote", cwd=wt_path)
        self.assertEqual(p_prom.returncode, 0, p_prom.stdout + "\n" + p_prom.stderr)
        self.assertTrue(os.path.isdir(os.path.join(ctx_dir, "05_decision")))

        p_arch = self.run_code_bin("ctx-archive", ["wt-feat-42", "--merged"], cwd=wt_path)
        self.assertEqual(p_arch.returncode, 0, p_arch.stdout + "\n" + p_arch.stderr)
        self.assertFalse(_ctx_compat.is_link(os.path.join(wt_path, ".z-context")))
        self.assertTrue(os.path.isdir(os.path.join(ws_dir, "_archive", "wt-feat-42")))

        p_list = self.run_code_bin("ctx-restore", ["-w", info["workspace"], "--list"], cwd=self.app_repo)
        self.assertEqual(p_list.returncode, 0, p_list.stderr)
        self.assertIn("wt-feat-42", p_list.stdout)

        wt_restored = os.path.join(self.tmp, "reopen", "wt-feat-42")
        p_rest = self.run_code_bin(
            "ctx-restore",
            ["-w", info["workspace"], "wt-feat-42", "--reason", "follow up", "--worktree", wt_restored],
            cwd=self.app_repo,
        )
        self.assertEqual(p_rest.returncode, 0, p_rest.stdout + "\n" + p_rest.stderr)
        self.assertTrue(os.path.isdir(ctx_dir))
        self.assertTrue(os.path.isdir(wt_restored))

    def test_dir_mode_and_hooks(self):
        plain_dir = os.path.join(self.home, "notes-dir")
        os.makedirs(plain_dir, exist_ok=True)

        hook_in = json.dumps({"cwd": plain_dir, "session_id": "s-fast"})
        p_fast = self.run_code_bin("ctx-hook", ["claude"], cwd=plain_dir, stdin_text=hook_in)
        self.assertEqual(p_fast.returncode, 0)
        self.assertIn("[z-agent hook]", p_fast.stdout)
        self.assertIn("ctx-start: skip", p_fast.stdout)

        p_on = self.run_code_bin("ctx-init", ["--on", "--topic", "alpha"], cwd=plain_dir)
        self.assertEqual(p_on.returncode, 0, p_on.stdout + "\n" + p_on.stderr)

        p_st = self.run_code_bin("ctx-start", ["--session", "s-alpha", "--topic", "alpha"], cwd=plain_dir)
        self.assertEqual(p_st.returncode, 0, p_st.stdout + "\n" + p_st.stderr)
        self.assertIn("Topic for this session: alpha", p_st.stdout)

        p_norm_on = self.run_code_bin("ctx-init", ["--on", "--topic", "t/nodelete"], cwd=plain_dir)
        self.assertEqual(p_norm_on.returncode, 0, p_norm_on.stdout + "\n" + p_norm_on.stderr)
        self.assertIn("(new topic, normalized from t/nodelete)", p_norm_on.stdout)
        p_norm_bs = self.run_code_bin("ctx-init", ["--on", "--topic", r"t\nodelete"], cwd=plain_dir)
        self.assertEqual(p_norm_bs.returncode, 0, p_norm_bs.stdout + "\n" + p_norm_bs.stderr)
        self.assertIn(r"(joined existing topic, normalized from t\nodelete)", p_norm_bs.stdout)
        p_norm_res = self.run_code_bin("ctx-resolve", ["--topic", "t / nodelete", "--json"], cwd=plain_dir)
        self.assertEqual(p_norm_res.returncode, 0, p_norm_res.stdout + "\n" + p_norm_res.stderr)
        self.assertEqual(json.loads(p_norm_res.stdout)["topic"], "t-nodelete")
        p_norm_st = self.run_code_bin("ctx-start", ["--session", "s-norm", "--topic", "t / nodelete"], cwd=plain_dir)
        self.assertEqual(p_norm_st.returncode, 0, p_norm_st.stdout + "\n" + p_norm_st.stderr)
        self.assertIn("Topic for this session: t-nodelete", p_norm_st.stdout)
        p_norm_sess = self.run_code_bin("ctx-session", ["--topic", r"t\nodelete", "s-norm-2"], cwd=plain_dir)
        self.assertEqual(p_norm_sess.returncode, 0, p_norm_sess.stdout + "\n" + p_norm_sess.stderr)
        p_norm_bl = self.run_code_bin("ctx-backlog", ["--topic", "t / nodelete"], cwd=plain_dir)
        self.assertEqual(p_norm_bl.returncode, 0, p_norm_bl.stdout + "\n" + p_norm_bl.stderr)
        p_norm_arch = self.run_code_bin("ctx-archive", ["--topic", "t / nodelete", "--abandoned"], cwd=plain_dir)
        self.assertEqual(p_norm_arch.returncode, 0, p_norm_arch.stdout + "\n" + p_norm_arch.stderr)
        for bad_topic, want in (
            ("../x", "ctx: topic name must start with"),
            (r"..\x", "ctx: topic name must start with"),
            ("fix bug.", "ctx: topic name cannot end with a dot"),
            ("con/", "ctx: topic name cannot use a Windows reserved device name"),
        ):
            p_bad = self.run_code_bin("ctx-init", ["--on", "--topic", bad_topic], cwd=plain_dir)
            self.assertNotEqual(p_bad.returncode, 0, bad_topic)
            self.assertIn(want, p_bad.stderr, bad_topic)

        agy_in = json.dumps({"workspacePaths": [plain_dir], "conversationId": "s-alpha"})
        p_agy = self.run_code_bin("ctx-hook", ["antigravity"], cwd=plain_dir, stdin_text=agy_in)
        self.assertEqual(p_agy.returncode, 0)
        agy_out = json.loads(p_agy.stdout)
        self.assertIn("[z-agent hook]", agy_out["injectSteps"][0]["systemMessage"]["systemMessage"])

        agy_sub = json.dumps({"workspacePaths": [plain_dir], "conversationId": "s-sub", "parentConversationId": "s-alpha"})
        p_sub = self.run_code_bin("ctx-hook", ["antigravity"], cwd=plain_dir, stdin_text=agy_sub)
        self.assertEqual(p_sub.stdout.strip(), "{}")

        turn_in = json.dumps({"cwd": plain_dir, "session_id": "s-alpha"})
        p_turn = self.run_code_bin("ctx-hook", ["claude", "turn"], cwd=plain_dir, stdin_text=turn_in)
        self.assertEqual(p_turn.returncode, 0)
        self.assertIn("[z-agent turn]", p_turn.stdout)
        self.assertIn("z-agent: on ", p_turn.stdout)

        p_cx = self.run_code_bin("ctx-hook", ["codex"], cwd=plain_dir, stdin_text=turn_in)
        self.assertEqual(p_cx.returncode, 0)
        cx_out = json.loads(p_cx.stdout)
        self.assertEqual(cx_out["hookSpecificOutput"]["hookEventName"], "SessionStart")
        self.assertIn("[z-agent hook]", cx_out["hookSpecificOutput"]["additionalContext"])

        p_cx_turn = self.run_code_bin("ctx-hook", ["codex", "turn"], cwd=plain_dir, stdin_text=turn_in)
        self.assertEqual(p_cx_turn.returncode, 0)
        cx_turn_out = json.loads(p_cx_turn.stdout)
        self.assertEqual(cx_turn_out["hookSpecificOutput"]["hookEventName"], "UserPromptSubmit")
        self.assertIn("[z-agent turn]", cx_turn_out["hookSpecificOutput"]["additionalContext"])

        self.run_code_bin("ctx-config", ["--global", "--publish-confirm", "ask"], cwd=plain_dir)
        pub_in = json.dumps({
            "tool_name": "PowerShell",
            "tool_input": {"command": "git.exe push origin feat"},
        })
        p_pub = self.run_code_bin("ctx-hook", ["claude", "publish"], cwd=plain_dir, stdin_text=pub_in)
        self.assertEqual(p_pub.returncode, 0)
        pub_out = json.loads(p_pub.stdout)
        self.assertEqual(pub_out["hookSpecificOutput"]["permissionDecision"], "ask")

        safe_in = json.dumps({
            "tool_name": "PowerShell",
            "tool_input": {"command": "git.exe status"},
        })
        p_safe = self.run_code_bin("ctx-hook", ["claude", "publish"], cwd=plain_dir, stdin_text=safe_in)
        self.assertEqual(p_safe.stdout, "")

        p_off = self.run_code_bin("ctx-init", ["--off"], cwd=plain_dir)
        self.assertEqual(p_off.returncode, 0, p_off.stdout + "\n" + p_off.stderr)
        self.assertIn("Status line: z-agent: off", p_off.stdout)


class StrategyAndFanoutTests(IsolatedTestCase):
    def test_strategy_status_and_gaps(self):
        _init_git_repo(self.ctx_repo, self.env)
        _init_git_repo(self.strat_repo, self.env)
        os.makedirs(os.path.join(self.strat_repo, "okr"), exist_ok=True)
        os.makedirs(os.path.join(self.strat_repo, "promo"), exist_ok=True)
        _ctx_compat.write_text_lf(
            os.path.join(self.strat_repo, "STRATEGY.md"),
            "---\n"
            "as_of: 2026-04-01\n"
            "review_by: 2099-12-31\n"
            "active_layers: [okr, promo, deadlines, non_goals]\n"
            "okr_file: okr/2026-q4.md\n"
            "promo_file: promo/checklist.md\n"
            "---\n\n"
            "## Focus This Quarter\n- Ship Windows support\n\n"
            "## Deadlines & Gates\n- 2099-12-31: GA\n\n"
            "## Non-Goals\n- Legacy Python 2\n",
        )
        _ctx_compat.write_text_lf(
            os.path.join(self.strat_repo, "okr", "2026-q4.md"),
            "| ID | Priority | Owner | Deadline | Success Signal |\n"
            "|---|---|---|---|---|\n"
            "| KR100 | P0 | me | 2099-12-31 | Green tests |\n",
        )
        _ctx_compat.write_text_lf(
            os.path.join(self.strat_repo, "promo", "checklist.md"),
            "| ID | Criterion | Delta (Δ) |\n"
            "|---|---|---|\n"
            "| rp:CROSS_OS | Cross-platform delivery | Δ |\n",
        )

        p_str = self.run_code_bin("str-status")
        self.assertEqual(p_str.returncode, 0, p_str.stdout + "\n" + p_str.stderr)
        self.assertIn("Ship Windows support", p_str.stdout)
        self.assertNotIn("warning", p_str.stdout.lower())

        p_gaps = self.run_code_bin("ctx-impact", ["--gaps"])
        self.assertEqual(p_gaps.returncode, 0, p_gaps.stdout + "\n" + p_gaps.stderr)
        self.assertIn("rp:CROSS_OS", p_gaps.stdout)

    def test_z_fanout_dry_run_and_python_dropin(self):
        repo = os.path.join(self.home, "dev", "fanout-app")
        _init_git_repo(repo, self.env)

        ext_dir = os.path.join(self.tmp, "fanout.d")
        os.makedirs(ext_dir, exist_ok=True)
        _ctx_compat.write_text_lf(
            os.path.join(ext_dir, "10-custom.py"),
            "def resolve(raw):\n"
            "    if raw.startswith('t/'):\n"
            "        n = raw[2:]\n"
            "        return {'kind': 'ticket', 'id': n, 'ref': raw, 'fetch': 'ticket view ' + n, 'trailer': 'BUGS=[' + n + ']'}\n"
            "    return None\n"
            "def select():\n"
            "    return ['custom-agent', '--yolo']\n"
            "ISSUE_RESOLVERS = [resolve]\n"
            "AGENT_SELECTORS = [select]\n",
        )

        env = dict(self.env)
        env["HERDR_ENV"] = "1"
        env["Z_FANOUT_EXT_DIR"] = ext_dir

        p = self.run_code_bin(
            "z-fanout",
            ["--dry-run", "--issue", "t/999", "--branch", "zw/sample-999", "--title", "Fix crash"],
            cwd=repo,
            env=env,
        )
        self.assertEqual(p.returncode, 0, p.stdout + "\n" + p.stderr)
        self.assertIn("mux=herdr", p.stdout)
        self.assertIn("branch=zw/sample-999", p.stdout)
        self.assertIn("agent=custom-agent", p.stdout)
        self.assertIn("trailer=BUGS=[999]", p.stdout)

    def test_z_fanout_matches_parent_cli(self):
        repo = os.path.join(self.home, "dev", "fanout-parent")
        _init_git_repo(repo, self.env)
        stubs = os.path.join(self.tmp, "stubs")
        os.makedirs(stubs, exist_ok=True)
        for cli in ("claude", "codex", "agy"):
            path = os.path.join(stubs, cli + (".cmd" if _ctx_compat.IS_WINDOWS else ""))
            _ctx_compat.write_text_lf(path, "")
            os.chmod(path, 0o755)

        for var, cli in (
            ("CLAUDE_CODE_SESSION_ID", "claude"),
            ("CODEX_THREAD_ID", "codex"),
            ("ANTIGRAVITY_CONVERSATION_ID", "agy"),
        ):
            env = dict(self.env, HERDR_ENV="1", Z_FANOUT_EXT_DIR=os.path.join(self.tmp, "no-ext"))
            env["PATH"] = stubs + os.pathsep + env["PATH"]
            env[var] = "sid-1"
            p = self.run_code_bin(
                "z-fanout",
                ["--dry-run", "--task", "Parent", "--branch", "zw/parent", "--title", "Parent"],
                cwd=repo,
                env=env,
            )
            self.assertEqual(p.returncode, 0, p.stdout + "\n" + p.stderr)
            self.assertIn("agent=%s " % cli, p.stdout)

    def test_z_gauntlet_init_schema_and_detect(self):
        project = os.path.join(self.tmp, "gauntlet-proj")
        os.makedirs(project)
        state_root = os.path.join(self.tmp, "gauntlet state")
        env = dict(self.env, Z_GAUNTLET_STATE_DIR=state_root)

        p_init = self.run_code_bin("z-gauntlet", ["init", "--workdir", project, "--name", "smoke"], env=env)
        self.assertEqual(p_init.returncode, 0, p_init.stdout + "\n" + p_init.stderr)
        info = json.loads(p_init.stdout)
        self.assertTrue(os.path.isdir(info["run_dir"]))
        self.assertTrue(os.path.isdir(info["bar_dir"]))
        self.assertTrue(_ctx_compat.same_path(info["workdir"], project))
        self.assertEqual(
            info["progress_url"],
            Path(_ctx_compat.canon_path(info["progress_html"])).as_uri(),
        )
        self.assertTrue(info["progress_url"].startswith("file://"))
        self.assertTrue(info["progress_url"].endswith("/progress.html"))
        self.assertIn("%20", info["progress_url"])
        self.assertNotIn(" ", info["progress_url"])
        self.assertFalse(os.path.exists(os.path.join(project, ".gauntlet")))

        p_schema = self.run_code_bin("z-gauntlet", ["schema"], env=env)
        self.assertEqual(p_schema.returncode, 0, p_schema.stdout + "\n" + p_schema.stderr)
        self.assertIn("measurable_bar is builder-only", p_schema.stdout)

        p_detect = self.run_code_bin("z-gauntlet", ["detect"], env=env)
        self.assertEqual(p_detect.returncode, 0, p_detect.stdout + "\n" + p_detect.stderr)
        self.assertIsInstance(json.loads(p_detect.stdout).get("installed"), list)

        p_prune = self.run_code_bin("z-gauntlet", ["prune", "--dry-run", "--json"], env=env)
        self.assertEqual(p_prune.returncode, 0, p_prune.stdout + "\n" + p_prune.stderr)
        prune_info = json.loads(p_prune.stdout)
        self.assertEqual(prune_info["removed"], [])
        self.assertEqual(prune_info["keep"], 5)
        self.assertTrue(prune_info["dry_run"])


def main():
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    runner = unittest.TextTestRunner(verbosity=2)
    result = runner.run(suite)
    passed = result.testsRun - len(result.failures) - len(result.errors) - len(result.skipped)
    failed = len(result.failures) + len(result.errors)
    print("pass=%d fail=%d" % (passed, failed))
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main())
