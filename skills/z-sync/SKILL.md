---
name: z-sync
description: >-
  Interactively configure and manage periodic git repository synchronization
  (~/.config/z-agent/sync.json and OS timers) using z-sync. Walks the user
  through adding, editing, removing, inspecting, resuming, or running tracked
  repositories, AI conflict resolution, notifications, and OS timer setup with
  plain-language prompts. Use when the user invokes /z-sync, $z-sync, or asks
  to set up or manage periodic repo sync.
---

# z-sync

Guide the user through `~/.config/z-agent/bin/z-sync` step by step using a multiple-choice question tool (Antigravity `ask_question`, Claude Code `AskUserQuestion`, Codex `request_user_input`, each requiring at least two options because the UI's built-in `Other` entry does not count toward the schema minimum), or a numbered list when none is available. Never pass a single-option list to the question tool; when fewer than two options exist, auto-select a sole obvious choice, ask in plain text, or add an explicit `Cancel` option. On Windows in Git Bash, append `.cmd` to commands under `~/.config/z-agent/bin/`.

Do not assume the user knows every flag or option up front. Explain each choice in one plain sentence before asking.

## Before Asking

Run these read-only checks quietly in one shell call:

```bash
~/.config/z-agent/bin/z-sync status --json 2>/dev/null || true
~/.config/z-agent/bin/z-sync config --show 2>/dev/null || true
git rev-parse --is-inside-work-tree --show-toplevel --git-common-dir 2>/dev/null || true
git symbolic-ref --short HEAD 2>/dev/null || true
git remote 2>/dev/null || true
```

Also inspect `~/.config/z-agent/.code/.context` and `~/.config/z-agent/.code/.strategy` (if they exist as directories) so untracked z-agent data repositories can be offered as quick candidates.

When the current directory is inside a **linked worktree**, resolve the main repository root (the parent directory of `--git-common-dir`) as the primary candidate so deleting the worktree later does not break sync.

## Step 1: Choose an Action

Ask what the user wants to do first:

- If **no** repositories are tracked yet, put `(Recommended) Add a repository` first.
- If repositories are already tracked and the current main repo is not yet tracked, put `(Recommended) Add current repository` or `Show status` first.
- Otherwise put `(Recommended) Show status` first.

Actions to offer:
1. Show status (`z-sync status`)
2. Add a repository (`z-sync add`)
3. Set up AI conflict resolver — include this top-level option **only** when `ai_resolver` in `sync.json` is `null`
4. Edit a tracked repository (`z-sync edit`)
5. Remove a tracked repository (`z-sync remove`)
6. Resume a paused conflict (`z-sync resume`) — only when at least one entry has `sticky_conflict: true`
7. Run sync now (`z-sync run --all` or a chosen repo)
8. Global settings, AI conflict resolver, notifications, or OS timer (`z-sync config` / `z-sync timer`)

## Step 2: Action Flows

### Add a Repository

Ask one step at a time:

1. **Which repository?**
   - Collect candidates: `<main-repo-root>` (first, marked `(Recommended)`) if currently inside a git repo, plus any untracked `.context` or `.strategy` directories.
   - If two or more candidates exist, ask with the multiple-choice tool (the user can enter another path via `Other`).
   - If only one candidate exists, either ask in plain text to confirm it (or type another path), or pass that candidate plus `Cancel` (relying on `Other` for a custom path).
   - If no candidates exist, ask directly in plain text to type the repository path.
   - Once a path is chosen, inspect its remotes (`git -C <path> remote`) and current/default branch if it differs from the current directory.
2. **Which remote?**
   - If the repository has **only one** remote, select it automatically and tell the user in one line without asking.
   - If it has two or more remotes, ask the user to pick one (putting `origin` first if present).
3. **Which branch?**
   - Put the checked-out branch first with `(Recommended)`. If `HEAD` is detached, put the remote default branch (`refs/remotes/<remote>/HEAD`) or `main` first. Include other common local branches if relevant.
   - If only one local branch exists and `HEAD` is attached to it, select it automatically and tell the user in one line without asking. If `HEAD` is detached and only one candidate exists, ask in plain text to confirm it or enter another branch name. When two or more candidates exist, use the multiple-choice tool and let the user enter another branch via `Other`.
4. **Sync mode (`--mode`)** — explain briefly in plain words:
   - `(Recommended) ff` — download changes and update the local branch only when it can fast-forward cleanly without conflicts.
   - `rebase` — like `ff`, plus replay unpushed local commits on top of remote changes inside a temporary worktree when diverged (can invoke the configured AI resolver on conflict).
   - `fetch` — download remote commits only; never touch the local branch or working tree.
   - `notify` — check whether the remote moved without downloading; report via status and hooks.
5. **Automatic push (`--push`)** — default off.
   - `(Recommended) Off` — never push automatically.
   - `On` — push automatically when local commits are strictly ahead (non-force only). Before running `z-sync add --push --yes`, show the exact remote URL and note that timer-driven pushes happen outside the interactive agent publish guard.
6. **Check interval (`--interval`)** — default `15m`.
   - `(Recommended) Use default (15m)`
   - `5m` / `30m` / `1h` (or `Other` for a custom duration).
7. **Adaptive backoff (`--adaptive`)** — optional; ask briefly:
   - `(Recommended) Off` — keep the fixed interval.
   - `On` — after 3 consecutive checks with no changes, step up the interval (`15m -> 30m -> 1h`, capped at `1h`), resetting immediately when a change appears.
8. Run `z-sync add ...` (passing `--yes` only after the user explicitly confirmed push above), show the output, and if this is the first tracked repo or no timer is installed yet, ask whether to install the OS timer now.
   - Also mention `z-sync install-merge-driver <path>` if the user wants automatic `HANDOFF.md` frontmatter merging (`sessions:` union of newest 5, `updated:` max).

### Set up AI Conflict Resolver

1. Scan for installed headless AI CLIs on this machine:

   ```bash
   ~/.config/z-agent/bin/z-sync detect-ai --json
   ```

   This checks `~/.config/z-agent/sync.d/*.py`, `agy`, `claude`, and `codex` (verifying `codex exec --help` so unrelated binaries named `codex` are skipped).
2. Ask which AI CLI to connect:
   - If two or more CLIs are detected: list each candidate (`<name> — <path>`, appending `(current)` when `"current": true`) with the first marked `(Recommended)` (the currently running tool is already sorted first). Explain in one line that it runs non-interactively with auto-approved permissions **only inside a temporary detached worktree** when a rebase hits a conflict, and rely on `Other` for a custom command.
   - If **only one** CLI is detected: give the same one-line explanation and either include `Cancel` as the second option (the user can still enter a custom command via `Other`) or ask in plain text to confirm connecting it (or enter a custom command or cancel).
   - If **none** are detected: tell the user none were found on `PATH` and ask them in plain text to enter a custom command argv JSON (for example `["/path/to/cli", "-p", "--dangerously-skip-permissions", "{prompt}"]`), install a `~/.config/z-agent/sync.d/*.py` extension, or cancel.
3. Once the user picks an option:
   - Show the exact JSON object `{"cmd": [...], "timeout": 300}` that will be saved to `~/.config/z-agent/sync.json`.
   - Save it with:

     ```bash
     ~/.config/z-agent/bin/z-sync config --ai-resolver '<json>'
     ```

   - Note that `z-sync run` never auto-detects an AI CLI on its own; only the command saved here (or returned by `sync.d/*.py`) is invoked.
   - If a repo was previously paused on a conflict, offer to run `z-sync resume <path>` and `z-sync run <path>`.

### Edit / Remove / Resume

- For the eligible tracked entries (`<path> (<remote>/<branch>)`, or entries with `sticky_conflict: true` for **Resume**): if none exist, say so and stop; if only one exists, ask in plain text to confirm acting on it (or pass that entry plus `Cancel`); if two or more exist, list them as options.
- For **Edit**, ask which fields to change (mode, push, interval, adaptive backoff), confirm the remote URL if enabling `push`, then run `z-sync edit`.
- For **Remove**, confirm and run `z-sync remove` (skip a second confirmation if the user just confirmed the sole entry above).
- For **Resume**, run `z-sync resume <path>` and offer to run `z-sync run <path>`.

### Global Settings, AI Resolver, Notifications, or Timer

- Show current global settings (`z-sync config`).
- Ask which area to change:
  - **OS timer**: `install`, `uninstall`, or `status` (`z-sync timer ...`). Remind Linux users about `SSH_AUTH_SOCK` and `loginctl enable-linger` if they want sync to keep running after logout.
  - **AI conflict resolver**: explain that `z-sync` never auto-detects an AI CLI unless configured via `ai_resolver` (argv JSON list or `{"cmd": [...], "timeout": 300}` with optional `{prompt}` / `{prompt_file}` placeholder) or `~/.config/z-agent/sync.d/*.py` (`AI_RESOLVERS`). Ask for the command or `none` to disable.
  - **Notifications**: hook alerts (`ctx-start` once per session for unresolved issues, `ctx-remind` once per session per new issue) are always on. Offer to toggle `notify_desktop` (`on`/`off`) or set `notify_cmd` (JSON argv or `none`).
  - **Scheduling defaults**: `tick` (`1m`), `interval` (`15m`), `max_per_tick` (`10`), `max_parallel` (`4`), `adaptive_backoff`, `backoff_threshold` (`3`), `max_interval` (`1h`).
