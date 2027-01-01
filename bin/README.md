# `bin/`: CLI Commands and Internal Helpers

All executable commands live in `bin/` as standard-library Python scripts and resolve the repository root from their own path, so no `PATH` changes are required. Installed rules and skills invoke them through `~/.config/z-agent/bin/` (a symlink to `.code/bin` on Linux/macOS, and a directory of `.cmd` shims on Windows). See [Windows Notes](../SETUP.md#windows-notes) for running them from PowerShell and Git Bash.

Requirements: macOS, Linux, or Windows 11 (Developer Mode for unprivileged symlinks), `git` 2.31+, and Python 3.8+ (standard library only; locking uses `fcntl.flock` on POSIX and Win32 `LockFileEx` on Windows, with no external `flock` CLI).

## Setup and Installation

| Script | Role |
|---|---|
| `ctx-setup` | Check prerequisites, link `.context` and `.strategy` repos, set optional global settings (`--reply-lang`, `--context-lang`, `--publish-confirm`) and add missing config keys with their defaults, auto-wire `.githooks`, inspect/migrate local context bindings (`--migrate-links`), and optionally run `--install` and `--test` |
| `ctx-config` | View or update global (`~/.config/z-agent/config.json`) and workspace (`workspace.json`) `reply_language` and `context_language` settings, plus global-only `publish_confirm` |
| `ctx-install` | Link `~/.config/z-agent/.code`, expose `~/.config/z-agent/bin` (symlink on POSIX, `.cmd` shims on Windows), and install rules, skills, and hooks for Antigravity, Claude Code, and Codex (`--check`, `--uninstall`, `--tools`, `--with`, `--without`) |

## Session Lifecycle and Hooks

| Script | Role |
|---|---|
| `ctx-hook` | Entry point wired into `SessionStart` and per-turn hook events (`ctx-hook <tool> [turn]`) and the PreToolUse publish guard (`ctx-hook <tool> publish`, prints nothing unless it asks); injects the `ctx-start: skip` line for inactive dirs (writing it without spawning `ctx-start`, and inlining global reply language for turns, in plain non-git dirs) and logs to `~/.local/state/z-agent/hook.log` |
| `ctx-remind` | Print the per-turn reminder (`z-agent: on/off` footer, branch metrics, strategy focus, next open TODO item, and effective reply/context language) |
| `ctx-start` | Single-command session startup: runs `ctx-init` if needed, `ctx-session`, `ctx-workspace`, and `ctx-status` within a 9,000-byte / 240-line budget (spilling overflow to `~/.local/state/z-agent/spill/` and sweeping expired `--no-topic` markers after 30 days), listing the attached protocol under `Files to read`, and creating or repairing a worktree's `.z-context` shortcut |
| `ctx-init` | Bootstrap workspace and context directories under `.git/ctx-init.lock`, register local bindings in `~/.local/state/z-agent/links.json`, and manage dir mode (`--on [--topic] [--nested]`, `--off`), stale binding inspection/cleanup (`--prune [--dry-run \| <path> ...]`), and collision flags (`--existing`, `--main-branch`) |
| `ctx-session` | Append and deduplicate session IDs in `HANDOFF.md` `sessions:` (newest 5) under `.git/ctx-handoff.lock` |
| `ctx-save` | Stage and commit only the active branch or topic scope under `.git/ctx.lock` and literal pathspecs; supports `--workspace`, `--lesson`, `--backlog`, and `--archived` |
| `ctx-promote` | Promote a context from `lite` to `full` (`01_research/` through `05_decision/`) and print the directory guide |
| `ctx-archive` | Mark a context `--merged` or `--abandoned`, move it to `_archive/`, validate `## ★ Impact:` (or `--no-impact`), and detach linked worktrees safely with backup refs, removing their `.z-context` shortcut |
| `ctx-restore` | List archived contexts (`--list`) or move one back to its original name with `status: active` and a history entry, optionally attaching a worktree (`--worktree`): new from a leftover branch or local main, an existing linked worktree, or a detached leftover directory reattached in place. Deletes the backup ref when the checkout holds its commit, else moves it to `refs/z-agent/restored/`. Inside herdr it opens the checkout under the repo's workspace |

## Inspection, Decisions, Backlog, and Strategy

| Script | Role |
|---|---|
| `ctx-status` | Print focus goals, tier, promotion triggers, `HANDOFF.md` health, decision counts, backlog summary, recent history H1s, active branches, and cleanup or expiration candidates |
| `ctx-workspace` | Print workspace `AGENTS.md` and evaluated lessons for the current worktree or directory (read-only) |
| `ctx-lessons` | Evaluate and print workspace `_lessons/*.md` against HEAD or `--ref REV` (read-only) |
| `ctx-decide` | Count and lint `## ✓ Decision: D<n>` entries, `## ★ Impact:` entries in today's history, and `HANDOFF.md` links; prints the next decision ID |
| `ctx-backlog` | List and lint `_backlog/B<n>-*.md` (`--all` for every workspace), `take B<n>` into the active context (adding it to `TODO.md` and filling empty `HANDOFF.md` `metrics:` and `bug:`), or `drop B<n> "<reason>"` into `_archive/_dropped/` |
| `ctx-impact` | Aggregate `## ★ Impact:` entries across all workspaces by goal ID, `rp:`, and branch, with `--since`, `--until`, and `--gaps` |
| `str-status` | Print a standalone summary of `.strategy/STRATEGY.md` (focus, deadlines, non-goals, principles paths, rubric gaps) from any directory |
| `ctx-resolve` | Print the active context directory (`CTX_DIR`) and context repo root (`CTX_DATA`) for external companion tools (`--topic`, `--json`) |
| `z-fanout` | Fan out GitHub issue links, tracker extensions (`~/.config/z-agent/fanout.d/*.py`), or plain-text tasks into child herdr or Orca worktree workspaces and agent sessions |
| `z-sync` | Periodically check and sync tracked git repositories (`add`, `edit`, `remove`, `status`, `run`, `resume`, `config`, `timer`, `merge-driver-handoff`, `install-merge-driver`, `detect-ai`) |
| `z-gauntlet` | Deterministic Builder vs. blind harsh Critic loop runner across Antigravity, Claude Code, and Codex (`detect`, `init`, `schema`, `check`, `review-criteria`, `run` with `--resume` to continue an earlier run and `--pass-level beat\|match\|near` to let ties or small gaps pass, `prune`), storing run state and deliverables (unless `init --workdir <project>` is given) under `~/.local/state/z-agent/gauntlet/` and auto-sweeping older inactive runs to keep the 10 most recent across all projects (`Z_GAUNTLET_RETENTION_COUNT`, `0` disables auto-sweep) |

## Internal Helpers

Helper modules prefixed with `_` are imported or invoked by the CLI scripts above and are not intended as user-facing commands.

| File | Used by | Role |
|---|---|---|
| `_ctx_compat.py` | All `bin/` scripts and helpers | Cross-platform primitives for POSIX and Windows (file locking, process trees, symlinks, canonical paths, atomic replacement, UTF-8 stdio) |
| `_ctx_core.py` | All `ctx-*` scripts, `str-status`, `ctx-resolve` | Shared repo/context/topic path discovery and resolution, git helpers, workspace naming, frontmatter read/write, and scoped git commits under a lock |
| `_ctx_backlog.py` | `ctx-backlog`, `ctx-status`, `ctx-save`, `ctx-start` | Parse, sort, number, and lint `B<n>-<slug>.md` backlog item files |
| `_ctx_decisions.py` | `ctx-decide`, `ctx-status`, `ctx-save` | Parse and validate `## ✓ Decision:` records and `HANDOFF.md` decision bullets |
| `_ctx_handoff.py` | `ctx-session`, `ctx-status`, `ctx-restore`, `_ctx_core.py`, `_ctx_backlog.py` | Locked, atomic `HANDOFF.md` frontmatter edits, `sessions:` parsing, and the Current Status first sentence for topic and archive lists |
| `_ctx_impact.py` | `ctx-impact`, `ctx-status`, `ctx-archive`, `_ctx_decisions.py` | Shared parser and linter for `## ★ Impact:` entries |
| `_ctx_jsonspan.py` | `ctx-install` | Byte-preserving JSON member add, replace, and remove for tool hook configs |
| `_ctx_lang.py` | `ctx-config`, `ctx-setup`, `ctx-install`, `ctx-remind`, `ctx-hook`, `ctx-status` | Global config defaults (`DEFAULTS`), `publish_confirm`, global and workspace `reply_language` / `context_language` validation and merging, and `[z-agent turn]` formatting |
| `_ctx_lessons.py` | `ctx-lessons`, `ctx-workspace`, `ctx-status` | Evaluate `applies_if` conditions with OID caching and time budgets |
| `_ctx_publish.py` | `ctx-hook`, `ctx-install` | Publish target detection for the PreToolUse guard (built-in `git push`/`gh` patterns plus `~/.config/z-agent/publish.d/*.json`) and per-tool ask output |
| `_ctx_links.py` | `_ctx_core.py`, `ctx-init`, `ctx-hook`, `ctx-remind`, `ctx-start`, `ctx-status`, `ctx-archive`, `ctx-setup` | Locked local binding registry (`~/.local/state/z-agent/links.json`) for worktree and dir-mode contexts, the worktree `.z-context` shortcut, pruning, and legacy `.agent-context` migration |
| `_ctx_strategy.py` | `str-status`, `ctx-status`, `ctx-impact`, `ctx-remind`, `_ctx_backlog.py`, `_ctx_core.py` | Shared `STRATEGY.md` frontmatter and layer reader |
| `_ctx_sync.py` | `z-sync`, `_ctx_sync_timer.py`, `ctx-remind`, `ctx-start` | Periodic sync config/state, scheduling, non-interactive git runner, temporary-worktree rebase, optional AI conflict resolver (`sync.d/*.py`), `HANDOFF.md` merge driver, and per-session alert dedup |
| `_ctx_sync_timer.py` | `z-sync` | OS timer template generation, installation, removal, and status (`systemd`, `launchd`, Windows Task Scheduler, and `cron` fallback) |
| `_ctx_tiers.py` | `ctx-status`, `ctx-promote` | Full-tier directory guide text shared across scripts |
| `_ctx_todo.py` | `ctx-remind`, `ctx-save` | Count open/done checklist items in `TODO.md` and warn when empty |

## Extension Contract

External companion tools can reuse `z-agent` context resolution across Linux, macOS, and Windows without duplicating worktree or dir-mode logic by calling `ctx-resolve`:

```bash
~/.config/z-agent/bin/ctx-resolve [--topic <topic>] [--json]
```

See [AGENTS.md](../AGENTS.md#extension-contract-binctx-resolve) for stdout/stderr guarantees and full script behavior, or [README.md](../README.md) for the project overview.
