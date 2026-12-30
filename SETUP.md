# SETUP: Setting Up z-agent on a New Machine

Follow this guide when asked to set up `z-agent` on a machine.
Scripts handle everything deterministic; ask the user only for choices that require human judgment (such as data directory paths and optional modules).

## Prerequisites at a Glance

`bin/ctx-setup` checks every item below.

**Required**:

| Item | Requirement | If Missing |
|---|---|---|
| OS | macOS, Linux, or Windows 11 (Developer Mode enabled) | Windows: enable Developer Mode in Settings -> System -> For developers so unprivileged symlinks work |
| git | 2.31+ | macOS: `xcode-select --install`; Linux: package manager; Windows: Git for Windows (`winget install Git.Git`) |
| python | 3.8+, standard library only | macOS: `xcode-select --install`; Linux: package manager; Windows: python.org or `winget install Python.Python.3.13` (`python` on PATH, not the Microsoft Store alias; open a new terminal after installing) |
| git identity | `user.name` and `user.email` (repo-local or global) | Required because `ctx-save` commits. Ask the user for scope |
| Workflow | Context runs automatically in **git linked worktrees** (plain `git worktree` or worktree managers like herdr/Orca). Opt into other directories with `/z-ctx-on` | Unenabled main checkouts and plain directories are skipped by `ctx-start`; strategy layer still runs standalone if configured |

**Automatic**:

- Code location: clone anywhere. Scripts locate themselves from their own path; rules and skills resolve through `~/.config/z-agent/.code` and invoke commands through `~/.config/z-agent/bin` (a symlink to `.code/bin` on Linux/macOS, and `.cmd` shims on Windows).
- `core.hooksPath` (5MB commit guard) and compiled-output excludes: wired automatically on the context repo by `ctx-setup` and `ctx-init` when unset (or pointing to another or moved clone's `.githooks`). An existing custom `core.hooksPath` is left untouched and reported as `WARN`.
- Worktree location: works with plain `git worktree add` as well as worktree managers (herdr, Orca, Claude Code, Codex), including bare repos.
- Workspace name: derived automatically from the main repo path (`~/dev/my-app` -> `dev-my-app`).

**Recommended**:

| Item | Default Path | Reason |
|---|---|---|
| Context data repo (`--context`) | `~/z-agent-data/context` | Separate git repo storing session handoffs, history, and workspace lessons |
| Strategy data repo (`--strategy`) | `~/z-agent-data/strategy` | Separate git repo storing OKRs/goals, deadlines, non-goals, and growth rubric (works standalone even without context) |
| Rules, skills, and hooks (`--install`) | `~/.config/z-agent/.code` | Enables SessionStart hooks, rules, and `/z-*` skills in Antigravity, Claude Code, and Codex |
| GitHub SSH key | n/a | Needed only for `git push`; optional for local-only use |

**No external dependencies** on dotfiles repos, worktree managers, bash, or the `flock` CLI.
Cross-machine sync (`git pull`/`push`) is managed by the user, or optionally automated with `z-sync` (and the interactive `/z-sync` skill). On Linux user timers, ensure `SSH_AUTH_SOCK` is available to the timer service (or use a credential helper) and enable `loginctl enable-linger` if sync should keep running after logout. Timer-driven pushes (`push: true`, opt-in per repo) run outside interactive agent tool calls and are not checked by the PreToolUse `publish_confirm` guard.

### Windows Notes

- Windows cannot run the `<repo>/bin/...` commands in this guide directly. Pass the script to Python and keep the command on one line: `python <repo>/bin/ctx-setup --context ~/z-agent-data/context --install`.
- Windows PowerShell 5.1 passes `~` to programs unexpanded. `ctx-setup` expands it in `--context` and `--strategy`, but `git clone` creates a folder named `~` and Python cannot find the script, so write the clone destination and `<repo>` as `"$HOME/dev/z-agent"`.
- After installation, `~/.config/z-agent/bin/<command>` runs as written in PowerShell. Git Bash needs the `.cmd` suffix (`~/.config/z-agent/bin/ctx-status.cmd`).
- The `.cmd` shims and hook commands store the full path of the Python that ran the install. After upgrading or moving Python, run `python <repo>/bin/ctx-install` again.
- Uninstall with `python <repo>/bin/ctx-install --uninstall`. Running it through the shim also removes everything, but the shim deletes itself partway and exits with an error.

## 1. Ask the User for Paths & Modules (Required)

Before running `ctx-setup`, ask the user explicitly using the tool's multiple-choice question UI (Antigravity `ask_question`, Claude Code `AskUserQuestion`, Codex `request_user_input`, each requiring at least two options) so the user knows and remembers where their data lives (`~` expands to `$HOME` on POSIX and `%USERPROFILE%` on Windows, and drive paths like `D:/z-agent-data/context` also work):

1. **Context data directory** (`--context`):
   - Option 1: `(Recommended) ~/z-agent-data/context`
   - Option 2: `Skip (keep standalone inside the code repo, not recommended)`
   - (User may provide another path via `Other`.)
2. **Strategy data directory** (`--strategy`):
   - Option 1: `(Recommended) ~/z-agent-data/strategy`
   - Option 2: `Skip strategy layer`
   - (User may provide another path.)
   - **Important:** When the user enables strategy, inform them clearly that after installation finishes, they should run `/z-str-init` (`$z-str-init` in Codex) in a session to populate OKRs, deadlines, non-goals, and growth criteria (accepts plain text, pasted notes, or `.md`/`.csv` files).
3. **Rules, skills, hooks, and optional modules**:
   - Confirm running `--install`, whether to pass `--with strategy` (not automatic with `--strategy`), and whether to keep `publishing_approval` (enabled by default on first install).
4. **Global chat reply language** (`--reply-lang`, saved in `~/.config/z-agent/config.json`):
   - Briefly explain that this sets the default language agents use for chat replies across sessions (including directories where context is off).
   - Option 1: `(Recommended) Auto (follow prompt language)` (pass `--reply-lang auto` or omit)
   - Option 2: `English`
   - Option 3: `Korean` (or another language name / ISO code such as `ja`, `zh-cn`)
5. **Global context file language** (`--context-lang`, saved in `~/.config/z-agent/config.json`):
   - Briefly explain that this sets the default language for writing `HANDOFF.md`, `TODO.md`, `history/`, `_backlog/`, and `_lessons/` (script-parsed English headings/fields, verbatim quotes, and past `history/` stay unchanged).
   - Option 1: `(Recommended) Auto (follow prompt language)` (pass `--context-lang auto` or omit)
   - Option 2: `English`
   - Option 3: `Korean` (or another language name / ISO code)
   - New worktrees and `/z-ctx-on` inherit these global defaults automatically without prompting; per-workspace overrides are only changed on explicit user request with `ctx-config --workspace`.
6. **Tool confirmation before external publishing** (`--publish-confirm`, saved in `~/.config/z-agent/config.json`):
   - Explain what it controls with an example: "Right before the AI publishes something outside your machine, the tool itself (not the AI) can show a confirmation prompt. For example, when the AI tries to comment on an issue tracker, run `git push` or `gh pr create`, or vote on a code review, the prompt shows the target and the full text to be published and asks whether to allow it. When off, the AI asks for approval in chat only, following the `publishing_approval` rule."
   - Option 1: `Off (default)`: no tool prompt; the rule alone applies (pass `--publish-confirm off` or omit)
   - Option 2: `Force ask`: the tool prompts on every publish, even after "always allow" (`--publish-confirm force_ask`)
   - Option 3: `Ask`: the tool prompts, but targets marked "always allow" are not asked again (`--publish-confirm ask`)
   - Option 4: `Deny`: the tool blocks the publish, and the AI shows the target and full text so you run it yourself (`--publish-confirm deny`). Use this if you start sessions with `--dangerously-skip-permissions`, which auto-approves every tool prompt.
   - The prompt is installed for Antigravity and Claude (Claude has no "always allow" distinction, so both values prompt every time) and only while `publishing_approval` is on. Codex has no hook prompt yet and relies on the rule.

## 2. One-Command Setup

If a `--context` or `--strategy` path does not exist or is empty, `ctx-setup` creates it and runs `git init`. If it is already a git repo, it must be empty or match the role (`workspaces/` for `--context`, `STRATEGY.md` for `--strategy`). Context, strategy, and the code clone must be separate, non-nested repositories, and existing valid symlinks are never overwritten silently. If you already have a plain non-git strategy or context folder, run `git -C <path> init` first and retry.

```bash
# Link context & strategy repos + optional global settings + run checks + install rules, skills, and hooks
<repo>/bin/ctx-setup --context ~/z-agent-data/context --strategy ~/z-agent-data/strategy \
  [--reply-lang <lang|auto>] [--context-lang <lang|auto>] [--publish-confirm <off|ask|force_ask|deny>] \
  --install --with strategy [--test]
```

- `--reply-lang`, `--context-lang`, and `--publish-confirm` write machine-local settings to `~/.config/z-agent/config.json`. Every run also adds missing keys with their defaults (`auto`, `auto`, `off`), so the file always lists every option. Change settings anytime with `<repo>/bin/ctx-config`.
- `--install` invokes `ctx-install` for detected tools (`--tools`, `--with`, `--without` require `--install`).
- `--test` runs `tests/run` (or `tests/run.py` on Windows) in temporary directories at the end.
- Run the same command a second time: setup is complete when every line reports `OK` (or `INFO` for optional items) with no `FIX`, `WARN`, or `FAIL`.

## 3. Handling `ctx-setup` Output

```bash
<repo>/bin/ctx-setup
```

| Output | Action |
|---|---|
| `FAIL git` / `python` | Show the install hint and ask the user to install |
| `FAIL symlinks unavailable`, or a `cannot create symlink` error | Windows only. Ask the user to enable Developer Mode (Settings -> System -> For developers) and run again |
| `FAIL ... .context is a broken symlink` | Context repo moved. Ask the user for its path and run `ctx-setup --context <path>` |
| `FAIL .../.code points to a missing path` | Code clone moved. Run `ctx-setup --install` to relink `.code` |
| `FAIL .../.code points to another clone` (with `--install`) | Confirm with the user, remove `.code`, and re-run |
| `FAIL git user.name / user.email` | Ask for name, email, and scope (repo / global) and configure |
| `WARN ... .context is missing` | Running in standalone mode inside the code repo (flags any configured git remote because private context commits could be pushed there). Ask for a path (default `~/z-agent-data/context`) and run `ctx-setup --context <path>` |
| `WARN env ...` | A test override (`Z_AGENT_CONTEXT`, `Z_AGENT_STRATEGY`, `Z_AGENT_CONFIG`) is set. Unset for normal use |
| `WARN sessions use another clone` | Without `--install`, `.code` points to another clone. Confirm with the user, remove `.code`, and run `ctx-setup --install` to switch |
| `WARN core.hooksPath is already set` | The context repo has a custom `core.hooksPath` (local or global), so `ctx-setup` left it untouched. Ask the user before replacing it or chain `.githooks/pre-commit` from their hook |
| `WARN ... strategy module is off` | `.strategy` is linked while the `strategy` rule module is disabled. Run `ctx-install --with strategy` |
| `WARN some rules or skills are NOT loaded or incomplete` | `~/.codex/AGENTS.md` or a tool's rules or skills directory is a symlink whose target is broken, lacks expected `.code` links (or the Codex block), or still holds a disabled module link, so affected sessions run without those rules or skills. Tell the user; updating symlink targets needs their approval |
| `WARN links: stale ...` | A directory or target recorded in `~/.local/state/z-agent/links.json` is missing or replaced. Run `/z-ctx-prune` (interactive) or `ctx-init --prune` to clean stale bindings |
| `WARN links: legacy .agent-context symlink ...` | An existing worktree or dir-mode directory still uses a legacy `.agent-context` symlink. Run `ctx-setup --migrate-links` to move bindings into `links.json` and remove the symlinks |
| `WARN publish.d: ...` | A `~/.config/z-agent/publish.d/*.json` list is unreadable, so the publish guard ignores its targets. Fix the file or reinstall the companion repo that provides it |
| `WARN GitHub SSH` | Only needed for `git push`; safe to ignore for local-only use |
| `INFO strategy repo linked ..., not initialized yet` | Remind the user to run `/z-str-init` (`$z-str-init` in Codex) with plain text or `.md`/`.csv` files |

## 4. Install Details (`ctx-install`)

```bash
<repo>/bin/ctx-install                          # Install for detected tools (idempotent)
<repo>/bin/ctx-install --with strategy          # Enable strategy module (--without to disable)
<repo>/bin/ctx-install --tools claude,codex     # Target specific tools explicitly
<repo>/bin/ctx-install --check                  # Check status only
<repo>/bin/ctx-install --uninstall              # Remove only links, blocks, hooks, and .code created here
```

| Tool | Detection Directory | Rule Location | Skill Location | Hooks |
|---|---|---|---|---|
| Antigravity | `~/.gemini/config` or `~/.gemini/antigravity` | `~/.gemini/config/rules/<rule>.md` | `~/.gemini/config/skills/<skill>` (`/z-ctx-on`, `/z-str-init`) | Named groups `z-agent` (SessionStart), `z-agent-turn` (PreInvocation), and `z-agent-publish` (PreToolUse, with `publishing_approval`) in `~/.gemini/config/hooks.json` |
| Claude | `~/.claude` | `~/.claude/rules/<rule>.md` | `~/.claude/skills/<skill>` (`/z-ctx-on`, `/z-str-init`) | `hooks.SessionStart`, `hooks.UserPromptSubmit`, and `hooks.PreToolUse` (with `publishing_approval`) in `~/.claude/settings.json` (interactive sessions run after workspace trust) |
| Codex | `~/.codex` | `~/.codex/rules/<rule>.md` + block in `~/.codex/AGENTS.md` | `~/.agents/skills/<skill>` (`$z-ctx-on`, `$z-str-init`) | `hooks.SessionStart` and `hooks.UserPromptSubmit` in `~/.codex/hooks.json` (requires one-time approval in `/hooks`) |

- **Optional modules.** `strategy` (`agent_strategy.md`) and `publishing_approval` (`publishing_approval.md`, default on first install) are linked only when enabled; `agent_context.md` is always linked. Installed symlinks per tool are the state.
- **Hooks.** SessionStart runs `ctx-hook <tool>` (`~/.config/z-agent/.code/bin/ctx-hook` on POSIX, `"<python.exe>" "<.code>\bin\ctx-hook"` on Windows) and the per-turn event runs `ctx-hook <tool> turn`, each with a 6-second timeout. The per-turn hook injects a short `[z-agent turn]` reminder (a reply-ending `z-agent: on <workspace>/<context>` or `z-agent: off` line, goal, strategy focus, TODO state) on each new user turn; disable it in Antigravity with `"enabled": false` in the `z-agent-turn` group. Claude and Codex have no per-entry switch, and `ctx-install` re-adds a removed `UserPromptSubmit` entry. Unrelated entries in the same JSON file are preserved byte-for-byte. Logs go to `~/.local/state/z-agent/hook.log`.
- **Publish guard.** With `publishing_approval` on, the PreToolUse hook runs `ctx-hook <tool> publish` (6-second timeout), which reads `publish_confirm` on every call, so changes apply without reinstalling. It never allows a call: for a publish target it returns `ask`/`force_ask` (or `deny`) with the target and full text, and otherwise prints nothing. Shell patterns match anywhere in the command, so a command that only mentions `git push` also asks, while a publish hidden inside a script is missed. Targets are built-in `git push`/`gh` patterns plus `~/.config/z-agent/publish.d/*.json` lists from companion repos (format in `AGENTS.md`). Before relying on it, check once in a real session that the prompt shows a long reason in full.
- **Codex rules and symlinked directories.** Codex reads rules only through the block in `~/.codex/AGENTS.md`. When `~/.codex/AGENTS.md` or any tool's rules or skills directory is a symlink (for example, managed by dotfiles), `ctx-install` never writes into its target. If all expected `.code` links (or the Codex block) are already present in the target, it reports `OK`; otherwise it reports the missing or incomplete items (without claiming `on` for unloaded modules) and exits 3, which `ctx-setup` reports as `WARN`.
- **`--check`** reports status without modifying files and exits 1 when no tools are detected or when links or hooks are missing, drifted, shadowed, or point to another clone (exit 1 takes precedence over exit 3).
- **Skills.** Write-gated skills (`/z-ctx-on`, `/z-str-init`, `/z-str-update`) are user-invoked only (`disable-model-invocation: true` / `allow_implicit_invocation: false`). Other skills (`/z-ctx-off`, `/z-ctx-archive`, `/z-ctx-restore`, `/z-ctx-prune`, `/z-str-next`, `/z-str-review`, `/z-str-check`, `/z-fix`, `/z-fix-fanout`, `/z-task-relay`, `/z-gauntlet-loop`) can also be triggered by natural-language requests.
- **`--uninstall`** removes only symlinks, `~/.config/z-agent/bin`, the Codex block, hook entries, and `~/.config/z-agent/.code`. `.context`, `.strategy`, `~/.config/z-agent/config.json`, and all data repos stay untouched. It removes only our handler from mixed hook entries, deletes a hook config file only when `ctx-install` created it, and keeps `~/.config/z-agent/.code` (exiting 1) if any hook config still references `ctx-hook`.

## 5. First Use

- **Context (worktrees):** Open any linked git worktree (`git worktree add ...` or a worktree manager). The SessionStart hook runs `ctx-start` automatically.
- **Context (other directories):** Run `/z-ctx-on [topic]` (`$z-ctx-on` in Codex). Disable with `/z-ctx-off`.
- **Strategy (any session):** Run `/z-str-init` (`$z-str-init` in Codex) with plain text, pasted notes, or `.md`/`.csv` files to initialize `STRATEGY.md`, `okr/`, and `promo/`. Use `/z-str-update`, `/z-str-next`, `/z-str-review`, and `/z-str-check` afterward.
